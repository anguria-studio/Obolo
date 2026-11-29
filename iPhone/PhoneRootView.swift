import OboloCore
import SwiftUI

/// The app's shell: Home, Calendar and All in a Liquid Glass capsule, with the orange
/// + beside it opening the editor for a new subscription.
struct PhoneRootView: View {
    let model: PhoneLibrary

    enum Section: Hashable, CaseIterable {
        case home, calendar, all

        var title: LocalizedStringKey {
            switch self {
            case .home: "Home"
            case .calendar: "Calendar"
            case .all: "All"
            }
        }

        var symbol: String {
            switch self {
            case .home: "house"
            case .calendar: "calendar"
            case .all: "list.bullet"
            }
        }
    }

    @State private var section: Section = .home
    @State private var newSubscription: NewSubscription?
    @State private var showsSettings = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack(alignment: .bottom) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            // The design's fade under the bar, so the card and lists sink beneath it.
            LinearGradient(
                stops: [
                    .init(color: PhoneDS.Palette.bg100.opacity(0), location: 0),
                    .init(color: PhoneDS.Palette.bg100.opacity(0.92), location: 0.55),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 150)
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            PhoneTabBar(section: $section, onAdd: presentAdd)
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
        }
        .ignoresSafeArea(edges: .bottom)
        .background(PhoneDS.Palette.bg100)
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

    @ViewBuilder
    private var content: some View {
        switch section {
        case .home:
            HomeScreen(
                model: model,
                onAttention: { section = .all },
                onSettings: { showsSettings = true }
            )
            .ignoresSafeArea(edges: .bottom)
        case .calendar:
            CalendarPlaceholder()
                .safeAreaPadding(.bottom, 90)
        case .all:
            PhoneSubscriptionsView(model: model)
                .safeAreaPadding(.bottom, 70)
        }
    }

    private func presentAdd() {
        guard model.isLoaded, model.loadError == nil else { return }
        newSubscription = NewSubscription(draft: model.newDraft())
    }

    private struct NewSubscription: Identifiable {
        let id = UUID()
        let draft: SubscriptionDraft
    }
}

/// The floating bar: a glass capsule with the three sections and the orange +.
struct PhoneTabBar: View {
    @Binding var section: PhoneRootView.Section
    let onAdd: () -> Void
    @Namespace private var selection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                HStack(spacing: 0) {
                    ForEach(PhoneRootView.Section.allCases, id: \.self) { item in
                        tab(item)
                    }
                }
                .padding(4)
                .frame(height: 62)
                .glassEffect(.regular, in: Capsule())

                Button(action: onAdd) {
                    Image(systemName: "plus")
                        .font(.system(size: 24, weight: .regular))
                        .foregroundStyle(PhoneDS.Palette.accentInk)
                        .frame(width: 62, height: 62)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.tint(PhoneDS.Palette.accent).interactive(), in: Circle())
                .accessibilityLabel("Add subscription")
                .accessibilityIdentifier("add-subscription-tab")
            }
        }
    }

    private func tab(_ item: PhoneRootView.Section) -> some View {
        let isOn = section == item
        return Button {
            withAnimation(reduceMotion ? nil : .glide(0.3)) { section = item }
        } label: {
            VStack(spacing: 3) {
                Image(systemName: item.symbol)
                    .font(.system(size: 19, weight: .light))
                    .frame(height: 24)
                Text(item.title)
                    .font(PhoneDS.font(.monoMedium, 10))
                    .tracking(0.8)
                    .textCase(.uppercase)
            }
            .foregroundStyle(isOn ? PhoneDS.Palette.accent : PhoneDS.Palette.inkMuted)
            .frame(maxWidth: .infinity)
            .frame(height: 54)
            .background {
                if isOn {
                    Capsule()
                        .fill(PhoneDS.Palette.ink.opacity(0.1))
                        .matchedGeometryEffect(id: "tab", in: selection)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? [.isSelected, .isButton] : .isButton)
        .accessibilityIdentifier("tab-\(item)")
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

private struct PlaceholderSheet: View {
    let title: LocalizedStringKey
    let text: LocalizedStringKey
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Text(text)
                .font(PhoneDS.font(.sans, 15))
                .foregroundStyle(PhoneDS.Palette.inkMuted)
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
