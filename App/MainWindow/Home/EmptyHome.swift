import AppKit
import EventKit
import SwiftUI
import UserNotifications
import OboloCore
#if OBOLO_MAIL_PREVIEW
import OboloImport
#endif

/// Home before the first subscription.
///
/// The top card offers Add subscription and Import CSV. The bottom card offers notification,
/// calendar and logo setup. All three settings remain available after the first
/// subscription.
///
/// Right after the first subscription is saved, Home stays like this for a moment:
/// the slab fills in that subscription's category colour and the text says so
/// (`firstSlab`). Then Home moves on to its normal layout (`onFinish`).
struct EmptyHomeView: View {
    let model: AppModel
    /// The first subscription, just saved.
    var firstSlab: Subscription.ID?
    var onFinish: () -> Void = {}

    var body: some View {
        VStack(spacing: DS.Size.gutter) {
            EmptySpendPanel(model: model, firstSlab: firstSlab, onFinish: onFinish)
                .frame(maxHeight: .infinity)
                .dsPanel()

            SetupPanel(model: model)
                .dsPanel()
        }
        .accessibilityIdentifier("home.empty")
    }

    /// The reminders step's line, with the default lead time from Settings:
    /// "Mac notifications, 2 days before by default."
    static func reminderStepDetail(leadDays: Int) -> String {
        "Mac notifications, \(OboloCore.Settings.reminderLeadText(days: leadDays)) by default."
    }
}

// MARK: - Spend panel

private struct EmptySpendPanel: View {
    let model: AppModel
    let firstSlab: Subscription.ID?
    let onFinish: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// How long the first-slab moment stays before Home moves on by itself.
    private static let beat: Duration = .seconds(4)

    private var currency: String { model.document.settings.baseCurrency }

    private var summary: SubscriptionSummary? {
        firstSlab.flatMap { id in model.ledger.summaries.first { $0.subscription.id == id } }
    }

    var body: some View {
        let summary = summary
        VStack(alignment: .leading, spacing: 0) {
            Text("Monthly spend").dsLabel()
            HeroAmount(text: MoneyFormatting.amount(0, currency: currency), color: DS.Palette.inkDisabled)
                .padding(.top, 6)

            HStack(spacing: 8) {
                EmptySlab(layout: .home, fill: summary.map { DS.category($0.category.tint) })
                    .frame(width: EmptySlab.Layout.home.size.width, height: EmptySlab.Layout.home.size.height)

                ZStack(alignment: .leading) {
                    if let summary {
                        filledText(summary)
                            .transition(.asymmetric(
                                insertion: .opacity.animation(reduceMotion ? nil : .easeOut(duration: 0.3).delay(0.25)),
                                removal: .identity
                            ))
                    } else {
                        emptyText
                            .transition(.identity)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 18)
            }
            .frame(maxHeight: .infinity)
        }
        .padding(.horizontal, 22)
        .padding(.top, 18)
        .padding(.bottom, 20)
        // The moment holds for a beat, then Home moves on; "Go to Home" skips the wait.
        .task(id: firstSlab) {
            guard firstSlab != nil else { return }
            try? await Task.sleep(for: Self.beat)
            guard !Task.isCancelled else { return }
            onFinish()
        }
    }

    private var emptyText: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Nothing stacked up yet")
                .dsStyle(.heading)
                .foregroundStyle(DS.Palette.ink)
            Text("Add your subscriptions and Obolo shows where the money goes, what renews when, and how prices change.")
                .dsStyle(.bodySmall)
                .foregroundStyle(DS.Palette.inkMuted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)
            EmptyStateActions(model: model)
                .padding(.top, 16)
        }
    }

    private func filledText(_ summary: SubscriptionSummary) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                CategoryMarker(color: DS.category(summary.category.tint), size: 8)
                Text("\(summary.category.name) · \(MoneyFormatting.amount(summary.price, currency: summary.currency)) \(Self.unit(summary.cycle))")
                    .lineLimit(1)
            }
            .dsLabel()
            Text("\(summary.subscription.name) is your first slab")
                .dsStyle(.heading)
                .foregroundStyle(DS.Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)
            Text("Every category you add stacks on top of it.")
                .dsStyle(.bodySmall)
                .foregroundStyle(DS.Palette.inkMuted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)
            Button("Go to Home", action: onFinish)
                .buttonStyle(DSPrimaryButtonStyle(height: 32))
                .dsFocusRing(Capsule())
                .fixedSize()
                .padding(.top, 16)
        }
    }

    /// "/ mo", "/ 3 mo", "/ 2 yr": the label line's spaced form of the cycle. The count
    /// and unit come from `BillingCycle.compactPeriod`, as in the All list's "/2y".
    private static func unit(_ cycle: BillingCycle) -> String {
        let (count, unit) = cycle.compactPeriod
        return count == 1 ? "/ \(unit.abbreviation)" : "/ \(count) \(unit.abbreviation)"
    }
}

/// "Add subscription" and "Import CSV" ("Import…" in the Mail preview), the two ways into
/// an empty list: on Home and on All.
struct EmptyStateActions: View {
    let model: AppModel

    var body: some View {
        HStack(spacing: 8) {
            Button("Add subscription") { model.presentAdd() }
                .buttonStyle(DSPrimaryButtonStyle(height: 32))
                .dsFocusRing(Capsule())
            #if OBOLO_MAIL_PREVIEW
            // Import: email and files, the existing CSV import from File and Settings.
            Button("Import…") { model.openImport() }
                .buttonStyle(DSSecondaryButtonStyle(height: 32))
                .dsFocusRing(Capsule())
            #else
            Button("Import CSV") { ImportCoordinator.chooseAndPreview(model: model) }
                .buttonStyle(DSSecondaryButtonStyle(height: 32))
                .dsFocusRing(Capsule())
            #endif
        }
        .fixedSize()
    }
}

// MARK: - The empty slab

/// The slab on Home and on All, in the Mac's colours (`Shared/EmptySlabDrawing.swift`).
///
/// On Home it builds once per window (see `HomeBuildLog`), and its halo breathes only while
/// the window is key. All's copy is still.
struct EmptySlab: View {
    typealias Layout = EmptySlabDrawing.Layout

    var layout: Layout = .home
    var fill: Color?
    var animated = true

    @Environment(\.controlActiveState) private var activeState
    @Environment(\.homeBuildLog) private var buildLog

    var body: some View {
        EmptySlabDrawing(
            layout: layout,
            paint: EmptySlabDrawing.Paint(
                grid: DS.Palette.line, floor: DS.Palette.lineStrong, outline: DS.Palette.inkMuted,
                dot: DS.Palette.accent, dotEdge: DS.Palette.bg200
            ),
            fill: fill, animated: animated, isLive: activeState == .key, buildLog: buildLog
        )
    }
}

// MARK: - Set-up panel

/// "SET UP · N OF 3": the first-run window's three steps, all optional. Each answers
/// with "ON" or "CONNECTED" once done; Settings › Reminders holds the first two for
/// later, Settings › General the third. In the direct download logo fetching starts on,
/// so its step shows done from the start.
private struct SetupPanel: View {
    let model: AppModel

    @State private var notificationStatus: UNAuthorizationStatus?
    @State private var calendarStatus = CalendarSync.authorizationStatus

    private var settings: OboloCore.Settings { model.document.settings }

    private var notificationsOn: Bool {
        guard settings.notificationsEnabled, let notificationStatus else { return false }
        return notificationStatus == .authorized || notificationStatus == .provisional
    }

    private var calendarOn: Bool {
        settings.calendarSyncEnabled && settings.calendarIdentifier != nil && calendarStatus == .fullAccess
    }

    var body: some View {
        let done = (notificationsOn ? 1 : 0) + (calendarOn ? 1 : 0) + (model.canFetchLogos ? 1 : 0)
        VStack(alignment: .leading, spacing: 0) {
            Text("Set up · \(Text("\(done) of 3").foregroundStyle(DS.Palette.ink))")
                .dsLabel()

            SetupRow(
                title: "Remind me before renewals",
                detail: EmptyHomeView.reminderStepDetail(leadDays: settings.defaultReminderLeadDays),
                button: "Allow",
                doneText: "On",
                isDone: notificationsOn,
                action: allowNotifications
            )
            .padding(.top, 6)

            SetupRow(
                title: "Add payments to a calendar",
                detail: "One repeating event per subscription, in a calendar you pick.",
                button: "Connect",
                doneText: "Connected",
                isDone: calendarOn,
                action: connectCalendar
            )

            // The same switch as Settings › General › "Fetch logos from websites".
            SetupRow(
                title: "Fetch logos",
                detail: "Downloaded from the web",
                button: "Allow",
                doneText: "On",
                isDone: model.canFetchLogos,
                action: { model.setFetchLogos(true) }
            )
        }
        .padding(.horizontal, 22)
        .padding(.top, 14)
        .padding(.bottom, 8)
        .task { await refresh() }
        // A permission granted in System Settings shows here when the app comes back.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refresh() }
        }
    }

    private func refresh() async {
        calendarStatus = CalendarSync.authorizationStatus
        notificationStatus = await NotificationScheduler.authorizationStatus()
    }

    /// Asks for permission, the one place besides Settings that does. Denied before:
    /// only System Settings can change that, so it opens there.
    private func allowNotifications() {
        if notificationStatus == .denied {
            open(NotificationScheduler.settingsURL)
            return
        }
        Task {
            let granted = await NotificationScheduler.requestAuthorization()
            update {
                $0.hasCompletedFirstRun = true
                if granted { $0.notificationsEnabled = true }
            }
            // A fresh grant: whatever was skipped for want of permission can be queued.
            model.notifyServices()
            await refresh()
        }
    }

    /// Asks for calendar access and syncs into the first calendar, iCloud first so the
    /// alerts reach the phone; Settings › Reminders picks another.
    private func connectCalendar() {
        switch calendarStatus {
        case .denied, .restricted, .writeOnly:
            open("x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Calendars")
        default:
            Task {
                guard await CalendarSync.requestAccess() else {
                    await refresh()
                    return
                }
                let calendarID = CalendarSync.calendars().first?.calendarIdentifier
                update {
                    $0.hasCompletedFirstRun = true
                    $0.calendarIdentifier = calendarID
                    $0.calendarSyncEnabled = calendarID != nil
                }
                await refresh()
            }
        }
    }

    private func update(_ change: (inout OboloCore.Settings) -> Void) {
        var settings = model.document.settings
        change(&settings)
        model.updateSettings(settings)
    }

    private func open(_ string: String) {
        if let url = URL(string: string) { NSWorkspace.shared.open(url) }
    }
}

/// One step: the ring (filled with a check once done), the title and its line, and the
/// button, or the word that says it is done.
private struct SetupRow: View {
    let title: String
    let detail: String
    let button: String
    let doneText: String
    let isDone: Bool
    let action: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(isDone ? DS.Palette.accent : .clear)
                Circle().strokeBorder(isDone ? DS.Palette.accent : DS.Palette.lineStrong, lineWidth: DS.hairline)
                Check()
                    .stroke(DS.Palette.accentInk, style: StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round))
                    .frame(width: 10, height: 10)
                    .opacity(isDone ? 1 : 0)
            }
            .frame(width: 18, height: 18)

            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(DSFonts.font(DSFonts.sansRegular, size: 14))
                    .foregroundStyle(isDone ? DS.Palette.inkMuted : DS.Palette.ink)
                    .lineLimit(1)
                Text(detail)
                    .font(DSFonts.font(DSFonts.sansRegular, size: 12))
                    .foregroundStyle(DS.Palette.inkMuted)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if isDone {
                Text(doneText)
                    .dsStyle(.label)
                    .foregroundStyle(DS.Palette.positive)
            } else {
                Button(button, action: action)
                    .buttonStyle(DSSecondaryButtonStyle(height: 30, mono: true))
                    .dsFocusRing(Capsule())
            }
        }
        .padding(.vertical, 8)
        .frame(minHeight: 50)
        .overlay(alignment: .top) {
            Rectangle().fill(DS.Palette.line).frame(height: DS.hairline)
        }
        .accessibilityElement(children: .combine)
    }

    /// The checkmark path in a 24-unit box.
    private struct Check: Shape {
        func path(in rect: CGRect) -> Path {
            let s = rect.width / 24
            var path = Path()
            path.move(to: CGPoint(x: 5 * s, y: 12 * s))
            path.addLine(to: CGPoint(x: 10 * s, y: 17 * s))
            path.addLine(to: CGPoint(x: 19 * s, y: 7 * s))
            return path
        }
    }
}

// MARK: - Previews

#Preview("Home · empty") {
    MainWindow(model: .handoffPreview { $0.subscriptions = [] })
}
