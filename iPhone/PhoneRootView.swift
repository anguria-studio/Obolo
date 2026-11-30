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

    enum Section: Hashable, CaseIterable {
        case home, calendar, all
        /// The + circle: not a place, an action.
        case add
    }

    @State private var section: Section = .home
    @State private var newSubscription: NewSubscription?
    @State private var showsSettings = false
    @State private var monthPanel: MonthPanelRequest?
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TabView(selection: Binding(get: { section }, set: select)) {
            Tab(value: Section.home) {
                HomeScreen(
                    model: model,
                    monthPanel: $monthPanel,
                    onAttention: { section = .all },
                    onSettings: { showsSettings = true }
                )
            } label: {
                tabLabel("Home", symbol: "house")
            }
            .accessibilityIdentifier("tab-home")

            Tab(value: Section.calendar) {
                CalendarPlaceholder()
            } label: {
                tabLabel("Calendar", symbol: "calendar")
            }
            .accessibilityIdentifier("tab-calendar")

            Tab(value: Section.all) {
                PhoneSubscriptionsView(model: model)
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
        .preferredColorScheme(.dark)
        .sheet(item: $newSubscription) { route in
            PhoneSubscriptionEditor(model: model, original: nil, draft: route.draft)
        }
        .sheet(isPresented: $showsSettings) {
            PlaceholderSheet(title: "Settings", text: "Settings arrive in a later build.")
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.refreshLedger() }
        }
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

    /// The bar asked for `next`. The + opens the editor and leaves the bar on the tab
    /// it was on.
    private func select(_ next: Section) {
        guard next == .add else {
            section = next
            return
        }
        presentAdd()
    }

    /// The role that draws the + as the bar's separate trailing circle: `prominent` from
    /// iOS 27; on iOS 26 the search tab is the one drawn apart.
    private static var addRole: TabRole {
        if #available(iOS 27.0, *) { .prominent } else { .search }
    }

    /// An orange +, kept orange: the bar draws its other icons in its own colours.
    private static let addGlyph: UIImage = {
        let configuration = UIImage.SymbolConfiguration(pointSize: 20, weight: .medium)
        let image = UIImage(systemName: "plus", withConfiguration: configuration) ?? UIImage()
        return image.withTintColor(UIColor(red: 0xF2 / 255, green: 0x70 / 255, blue: 0x3A / 255, alpha: 1), renderingMode: .alwaysOriginal)
    }()

    private func presentAdd() {
        guard model.isLoaded, model.loadError == nil else { return }
        newSubscription = NewSubscription(draft: model.newDraft())
    }

    private struct NewSubscription: Identifiable {
        let id = UUID()
        let draft: SubscriptionDraft
    }
}

/// Calendar comes in a later pass.
private struct CalendarPlaceholder: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "calendar")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(PhoneDS.Palette.inkMuted)
            Text("Calendar")
                .font(PhoneDS.font(.sansMedium, 17))
                .foregroundStyle(PhoneDS.Palette.ink)
            Text("The payments calendar arrives in a later build.")
                .font(PhoneDS.font(.sans, 15))
                .foregroundStyle(PhoneDS.Palette.inkMuted)
                .multilineTextAlignment(.center)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PhoneDS.Palette.bg100)
    }
}

#if DEBUG
/// TEMPORARY: compares the background blacks (`PhoneBackground`).
private struct BackgroundSwitch: View {
    @Bindable private var choice = PhoneBackgroundChoice.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Background").phoneLabel()
            Picker("Background", selection: $choice.background) {
                ForEach(PhoneBackground.allCases) { Text($0.name).tag($0) }
            }
            .pickerStyle(.segmented)
        }
        .padding(.horizontal, 24)
    }
}
#endif

private struct PlaceholderSheet: View {
    let title: LocalizedStringKey
    let text: LocalizedStringKey
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                Text(text)
                    .font(PhoneDS.font(.sans, 15))
                    .foregroundStyle(PhoneDS.Palette.inkMuted)
                #if DEBUG
                BackgroundSwitch()
                #endif
            }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(PhoneDS.Palette.bg100)
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
        .presentationDetents([.medium])
    }
}
