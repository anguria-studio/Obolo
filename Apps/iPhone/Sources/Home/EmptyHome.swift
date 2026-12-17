import OboloCore
import SwiftUI
import UIKit

/// Home before the first subscription, and as it comes in.
struct EmptyHome: View {
    let model: Library
    let reminders: Reminders
    /// The first subscription, just saved.
    let first: Subscription.ID?
    /// It is in front, and nothing is over it.
    let isOnScreen: Bool
    let onSettings: () -> Void
    let onImport: () -> Void
    let onAdd: () -> Void
    let onHome: () -> Void
    /// iCloud turned on from here: looking, or it failed.
    var cloudLook: CloudLook.Phase = .idle
    /// Starts sync, or starts it again.
    var onCloud: () -> Void = {}

    /// What the slab leaves its room to.
    @State private var wordsHeight: CGFloat = 198
    @State private var setUpHeight: CGFloat = 222
    @State private var asksCloud = false
    @Environment(\.homeBuildLog) private var buildLog
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let slab = CGSize(width: 340, height: 235)
    private static let topGap: CGFloat = 52

    private var summary: SubscriptionSummary? {
        first.flatMap { id in model.ledger.summaries.first { $0.id == id } }
    }

    private var isRemindersOn: Bool { model.document.settings.notificationsEnabled && reminders.permission == .allowed }
    /// Sync, in a build that may sync; the step isn't there in another.
    private var cloud: LibrarySync? { model.sync.flatMap { $0.environment == nil ? nil : $0 } }
    private var cloudStep: CloudSetupStep? {
        guard let cloud else { return nil }
        if cloudLook == .looking || cloud.isActing { return .syncing }
        return cloud.setupStep
    }
    private var steps: [Bool] {
        [cloudStep.map { $0 == .on }, isRemindersOn, model.canFetchLogos].compactMap { $0 }
    }
    private var isLooking: Bool { cloudLook == .looking && first == nil }
    private var stepsDone: Int { steps.count(where: { $0 }) }
    /// The card goes when everything in it is done.
    private var isSetUp: Bool { stepsDone == steps.count }

    var body: some View {
        GeometryReader { proxy in
            let top = max(0, proxy.safeAreaInsets.top - 2)
            let width = proxy.size.width - 32
            VStack(spacing: 0) {
                topRow
                ScrollView {
                    content(width: width, height: proxy.size.height + proxy.safeAreaInsets.top - top - 44)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicators(.hidden)
            }
            .padding(.horizontal, 16)
            .padding(.top, top)
            .frame(width: proxy.size.width, height: proxy.size.height + proxy.safeAreaInsets.top, alignment: .top)
            .ignoresSafeArea(edges: .top)
        }
        .task { await reminders.refreshPermission() }
        .accessibilityIdentifier("home-empty")
    }

    private var topRow: some View {
        HStack(spacing: 8) {
            Text("Obolo")
                .font(DesignSystem.font(.sansMedium, 26))
                .tracking(-0.26)
                .foregroundStyle(DesignSystem.Palette.ink)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            HomeSettingsButton(action: onSettings)
        }
        .frame(minHeight: 44)
        .padding(.leading, 4)
        .padding(.trailing, 2)
    }

    /// The slab gives way first, then the gap over it; then the page scrolls.
    private func content(width: CGFloat, height: CGFloat) -> some View {
        let rest = 30 + wordsHeight + (isSetUp ? 0 : 24 + setUpHeight) + HomeScreen.bottomReserve
        let room = height - rest
        let gap = min(Self.topGap, max(8, room - Self.slab.height))
        let full = min(Self.slab.height, Self.slab.height * width / Self.slab.width)
        let slab = min(full, max(130, room - gap))
        let scale = slab / Self.slab.height
        let layout = EmptySlabDrawing.Layout(
            size: CGSize(width: Self.slab.width * scale, height: slab),
            center: CGPoint(x: 170 * scale, y: 132.5 * scale), scale: 1.25 * scale, lineScale: 1.1
        )
        return VStack(spacing: 0) {
            EmptySlabDrawing(
                layout: layout,
                paint: EmptySlabDrawing.Paint(
                    grid: DesignSystem.Palette.line, floor: DesignSystem.Palette.lineStrong, outline: DesignSystem.Palette.inkMuted,
                    dot: DesignSystem.Palette.accent, dotEdge: DesignSystem.Palette.bg100
                ),
                fill: summary.map { DesignSystem.category($0.category.tint) },
                isLive: isOnScreen, buildLog: buildLog, isReady: isOnScreen, isLooking: isLooking
            )
            .frame(width: layout.size.width, height: layout.size.height)
            .padding(.top, gap)
            VStack(spacing: 0) {
                ZStack(alignment: .top) {
                    if let summary {
                        filledText(summary)
                            .transition(.asymmetric(
                                insertion: .opacity.animation(reduceMotion ? nil : .easeOut(duration: 0.3).delay(0.25)),
                                removal: .identity
                            ))
                    } else if isLooking {
                        lookingText.transition(.opacity)
                    } else {
                        emptyText.transition(.identity)
                    }
                }
                .frame(maxWidth: .infinity)
                buttons(width: width).padding(.top, 24)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { wordsHeight = $0 }
            .padding(.top, 30)
            Spacer(minLength: 24)
            if !isSetUp {
                setUp
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { setUpHeight = $0 }
                    .transition(.opacity)
            }
        }
        .padding(.bottom, HomeScreen.bottomReserve)
        .frame(width: width)
        .frame(minHeight: height)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: isSetUp)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: isLooking)
    }

    // MARK: Words

    private var emptyText: some View {
        VStack(spacing: 6) {
            heading("Nothing stacked up yet")
            detail("Add your subscriptions to see where the money goes and what renews when.")
        }
    }

    private var lookingText: some View {
        VStack(spacing: 6) {
            heading("Looking in iCloud")
            detail("Subscriptions you have on your Mac will stack up here.")
        }
    }

    private func filledText(_ summary: SubscriptionSummary) -> some View {
        let period = OnboardingText.period(summary.cycle)
        let price = HomeText.amount(summary.price, currency: summary.currency, locale: locale)
        return VStack(spacing: 6) {
            HStack(spacing: 7) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(DesignSystem.category(summary.category.tint))
                    .frame(width: 8, height: 8)
                Text(verbatim: "\(summary.category.name) · \(price) \(period)")
                    .phoneLabel()
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .padding(.bottom, 2)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: "\(summary.category.name), \(HomeText.spokenAmount(summary.price, currency: summary.currency, locale: locale)) \(period)"))
            heading("\(summary.name) is your first slab")
            detail("Every category you add stacks on top of it.")
        }
    }

    private func heading(_ text: String) -> some View {
        Text(verbatim: text)
            .font(DesignSystem.font(.sansMedium, 20))
            .tracking(-0.2)
            .foregroundStyle(DesignSystem.Palette.ink)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    private func detail(_ text: String) -> some View {
        Text(verbatim: text)
            .font(DesignSystem.font(.sans, 15))
            .foregroundStyle(DesignSystem.Palette.inkMuted)
            .multilineTextAlignment(.center)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 18)
    }

    private func buttons(width: CGFloat) -> some View {
        HStack(spacing: 10) {
            Button(first == nil ? "Import" : "Go to Home", action: first == nil ? onImport : onHome)
                .buttonStyle(OnboardingButtonStyle(isPrimary: false))
                .frame(width: max(0, (width - 10) / 2.35))
                .accessibilityIdentifier(first == nil ? "empty-import" : "first-home")
            Button(first == nil ? "Add subscription" : "Add another", action: onAdd)
                .buttonStyle(OnboardingButtonStyle(isPrimary: true))
                .accessibilityIdentifier(first == nil ? "empty-add" : "first-another")
        }
        // Another subscription is another button, not the same one with other words.
        .id(first == nil)
    }

    // MARK: Set up

    private var setUp: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Set up · \(Text(verbatim: "\(stepsDone) of \(steps.count)").foregroundStyle(DesignSystem.Palette.ink))")
                .phoneLabel(size: 11)
                .padding(.horizontal, 16)
                .padding(.vertical, 13)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: "Set up, \(stepsDone) of \(steps.count)"))
                .accessibilityAddTraits(.isHeader)
            if let step = cloudStep {
                SetUpRow(
                    title: "Sync with iCloud",
                    detail: step.detail,
                    button: step.button,
                    isDone: step == .on,
                    note: step == .syncing ? step.button : nil,
                    isWarning: step == .retry || step == .review,
                    identifier: "setup-cloud",
                    action: { if step == .off { asksCloud = true } else { onCloud() } }
                )
            }
            SetUpRow(
                title: "Remind me before payments",
                detail: RemindersSection.summary(model.document.settings, calendar: model.calendar, locale: locale),
                button: reminders.permission == .refused ? "Open" : "Allow",
                isDone: isRemindersOn,
                identifier: "setup-reminders",
                action: allow
            )
            SetUpRow(
                title: "Fetch logos",
                detail: "Downloaded from the web",
                button: "Allow",
                isDone: model.canFetchLogos,
                identifier: "setup-logos",
                action: { model.setFetchLogos(true) }
            )
        }
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(DesignSystem.Palette.bg200))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(DesignSystem.Palette.line, lineWidth: 1))
        // Settings' switch asks the same before it starts.
        .alert("Start iCloud sync?", isPresented: $asksCloud) {
            Button("Cancel", role: .cancel) {}
            Button("Start Sync", action: onCloud)
        } message: {
            Text("Obolo makes a local backup and checks iCloud. If both libraries have subscriptions, you can review the changes before syncing.")
        }
    }

    /// Settings' switch, turned on; refused before, only iOS Settings can change that.
    private func allow() {
        if reminders.permission == .refused {
            if let url = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) }
            return
        }
        // A write that failed leaves the card as it was.
        Task { try? await reminders.turn(true, in: model) }
    }
}

/// One step: its ring, its words, and its pill or that it is done.
private struct SetUpRow: View {
    let title: String
    let detail: String
    let button: String
    let isDone: Bool
    /// In place of the pill, while it is under way.
    var note: String?
    var isWarning = false
    let identifier: String
    let action: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(isDone ? DesignSystem.Palette.accent : .clear)
                .overlay(Circle().strokeBorder(isDone ? DesignSystem.Palette.accent : DesignSystem.Palette.lineStrong, lineWidth: 1))
                .overlay {
                    if isDone {
                        Image(systemName: "checkmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(DesignSystem.Palette.accentInk)
                    }
                }
                .frame(width: 20, height: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: title)
                    .font(DesignSystem.font(.sans, 15))
                    .foregroundStyle(isDone ? DesignSystem.Palette.inkMuted : DesignSystem.Palette.ink)
                Text(verbatim: detail)
                    .font(DesignSystem.font(.sans, 13))
                    .foregroundStyle(isWarning ? DesignSystem.Palette.warning : DesignSystem.Palette.inkMuted)
            }
            .phoneLineLimit()
            .minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            if isDone {
                Text(verbatim: "On")
                    .phoneLabel(size: 11, color: DesignSystem.Palette.positive)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: "On"))
            } else if let note {
                Text(verbatim: note)
                    .phoneLabel(size: 11)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: note))
            } else {
                Button(button, action: action)
                    .buttonStyle(FormPillStyle(height: 30))
                    .accessibilityLabel(Text(verbatim: "\(button), \(title)"))
                    .accessibilityIdentifier(identifier)
            }
        }
        .padding(.horizontal, 16)
        .largerTextPadding()
        .frame(minHeight: 60)
        .overlay(alignment: .top) { DesignSystem.Palette.line.frame(height: 1) }
    }
}

/// Home's two large buttons.
private struct OnboardingButtonStyle: ButtonStyle {
    let isPrimary: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(DesignSystem.font(.sansMedium, 17))
            .foregroundStyle(isPrimary ? DesignSystem.Palette.accentInk : DesignSystem.Palette.ink)
            .phoneLineLimit()
            .multilineTextAlignment(.center)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 8)
            .largerTextPadding()
            .frame(maxWidth: .infinity)
            .frame(minHeight: 50)
            .background(Capsule().fill(isPrimary ? DesignSystem.Palette.accent : .clear))
            .overlay(Capsule().strokeBorder(isPrimary ? .clear : DesignSystem.Palette.lineStrong, lineWidth: 1))
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(Capsule())
    }
}
