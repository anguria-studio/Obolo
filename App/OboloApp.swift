import AppKit
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications
import OboloCore
#if OBOLO_MAIL_PREVIEW
import OboloImport
#endif

@main
struct OboloApp: App {

    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model: AppModel

    /// A plain `let`, not `@State`: it is created once, never replaced, and it has to
    /// be readable from `init` — which is the last moment early enough to catch a
    /// notification that launched the app.
    private let responder = NotificationResponder()

    @Environment(\.openWindow) private var openWindow

    init() {
        #if OBOLO_SYNC_VALIDATION
        Self.refuseToTouchARealLibrary()
        #endif
        let storeURL: URL
        let deviceStateURL: URL
        #if !OBOLO_MAIL_PREVIEW
        let cloudSyncStateURL: URL
        #endif
        let iconsDirectory: URL
        do {
            storeURL = try AppPaths.storeURL()
            deviceStateURL = try AppPaths.deviceStateURL()
            #if !OBOLO_MAIL_PREVIEW
            cloudSyncStateURL = try AppPaths.cloudSyncStateURL()
            #endif
            iconsDirectory = try AppPaths.iconsDirectory()
        } catch {
            preconditionFailure(
                "Obolo cannot access its App Group container. Check the signing entitlements."
            )
        }

        LogoStore.configureSharedDirectory(iconsDirectory)
        let store = DocumentStore(url: storeURL)
        #if OBOLO_MAIL_PREVIEW
        let cloudSyncService = DisabledCloudSyncService()
        #else
        let cloudSyncService = CloudKitSyncService(
            stateStore: CloudSyncStateStore(url: cloudSyncStateURL),
            libraryStore: store,
            iconsDirectory: iconsDirectory,
            logos: LogoStore.shared
        )
        #endif
        let model = AppModel(
            store: store,
            deviceStateStore: DeviceStateStore(url: deviceStateURL),
            cloudSyncService: cloudSyncService
        )
        _model = State(initialValue: model)
        UNUserNotificationCenter.current().delegate = responder

        // The menu bar item, and the services a launch with no window still needs:
        // reminders and calendar sync are wired here rather than waiting for a scene.
        StatusItemController.shared.install(model: model)
        Self.installServices(model: model)
        AppDelegate.becameActive = { model.fetchLatestCloudChanges() }
        // Here, not from a window: a login launch may never build one, and quitting
        // from the status item must still write the pending debounced save. Not before
        // the document is read, when the model holds only the seeded template and a
        // write would put it over the real file.
        AppDelegate.flushBeforeTerminate = { [model] in
            guard model.isLoaded else { return }
            try? await model.flushSave()
        }
        #if OBOLO_MAIL_PREVIEW
        // The results kept from the last scan, never in a demo; then the scan is followed
        // for the bottom bar, the Dock and the notification. Must run before `MailFinderDemo.start`
        // so demo setup (e.g. `backgroundDone` unseen chip) is not overwritten.
        let isDemo = MailFinderDemo.requested != nil
        let importStore = !isDemo
            ? (try? ImportResultsStore.defaultDirectory()).map(ImportResultsStore.init(directory:)) : nil
        // Clear in Settings also removes the container's scan reports (`-scanReports`).
        // Saved email accounts live in the Keychain, and lookups ask the system resolver;
        // a demo keeps its own invented accounts in memory and asks no DNS.
        model.mailImport.dock = ImportDockProgress()
        model.mailImport.demoLibraryProvider = { MailFinderDemo.library }
        model.mailImport.isWindowVisible = {
            guard let window = NSApp.windows.first(where: { $0.identifier == MainWindowIdentityView.identifier }) else { return false }
            return window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
        }
        model.mailImport.postNotice = { state, notice, importOnScreen in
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
        model.mailImport.clearDeliveredNotice = {
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [MailFinderPresentation.endNoticeKey])
        }
        model.mailImport.begin(model: model, store: importStore,
                               reportsDirectory: importStore == nil ? nil : try? MailScanReport.defaultDirectory(),
                               accounts: isDemo ? nil : KeychainEmailAccountStore(),
                               resolver: isDemo ? nil : SystemDNSResolver(),
                               logoStore: isDemo ? nil : (try? AccountLogoStore.defaultDirectory()).map(AccountLogoStore.init(directory:)),
                               serviceLogoDirectory: isDemo ? nil : try? ServiceLogoStore.defaultDirectory())
        // `-finderDemo <state>`: the main window opens on Import, in that state, on synthetic data.
        if let demo = MailFinderDemo.requested {
            MailFinderDemo.start(demo, in: model.mailImport, model: model)
            if demo.opensImport { model.openImport() }
        }
        #endif
        // The one-time dark-logo pass, once the document has been read.
        Task { @MainActor in
            while !model.isLoaded { try? await Task.sleep(for: .milliseconds(100)) }
            await model.fetchDarkLogosOnce()
        }
    }

    #if OBOLO_SYNC_VALIDATION
    /// Before anything of the library is even named. Without an answer, it does not open.
    private static func refuseToTouchARealLibrary() {
        var reason: String?
        do {
            let support = AppPaths.supportDirectory(in: try AppPaths.containerURL()).deletingLastPathComponent()
            reason = SyncTestGuard.reason(support: support, ownName: AppPaths.directoryName)
            if reason == nil { try SyncTestGuard.mark(support: support, ownName: AppPaths.directoryName) }
        } catch {
            reason = "This sync test build cannot check this macOS account, so it did not open. \(error.localizedDescription)"
        }
        guard let reason else { return }
        NSApplication.shared.setActivationPolicy(.regular)
        let alert = NSAlert()
        alert.messageText = "Obolo Sync Test did not open"
        alert.informativeText = reason
        alert.addButton(withTitle: "Quit")
        NSApplication.shared.activate(ignoringOtherApps: true)
        alert.runModal()
        exit(0)
    }
    #endif

    /// Plugs the two real implementations into the model's hooks. The model has no
    /// import of `UserNotifications` or `EventKit` and no way to construct these; it
    /// simply calls whatever it is given, and does nothing when given nothing.
    ///
    /// Done in `init`, synchronously, so the hooks are in place before `AppModel.load()`
    /// (a task the model's own `init` enqueues) runs at all: its closing
    /// `notifyServices()` is then the launch's reschedule and calendar pass, with or
    /// without a window.
    private static func installServices(model: AppModel) {
        let scheduler = NotificationScheduler()
        let calendar = CalendarSync(model: model)
        // Twice each, on purpose: the hooks are what the model calls after a mutation,
        // the concrete properties are what the Data and Reminders panes need for the
        // things a one-method protocol has no business carrying.
        model.notificationScheduler = scheduler
        model.scheduler = scheduler
        model.calendarSync = calendar
        model.calendarService = calendar
    }

    // No forced appearance at the scene level. The main window and Settings each set
    // the dark colour scheme on their own content.

    var body: some Scene {
        Window("Obolo", id: OboloWindow.main) {
            // A fixed 640 × 640 window: `MainWindow` sizes itself, and the window takes
            // its size from the content.
            MainWindow(model: model)
                .background(MainWindowIdentityView())
                .modifier(AppWiring(model: model))
        }
        .windowResizability(.contentSize)
        .handlesExternalEvents(matching: ["intent"])
        .commands { commands }

        Settings {
            // `model:` because the Categories & currencies and Data panes edit the
            // document rather than the settings.
            PreferencesView(settings: model.settings, model: model)
        }
        .windowStyle(.hiddenTitleBar)
        // The window's size *is* the pane's: 560 wide, and as tall as the pane on
        // screen measured itself to be, up to the ceiling in `PreferencesView` — past
        // which that pane's `Form` scrolls. Without this AppKit picks a size of its
        // own and the taller panes are cut off at the bottom with nothing to scroll.
        .windowResizability(.contentSize)

        Window("Open-Source Licenses", id: OboloWindow.licenses) {
            ThirdPartyLicensesView()
        }
        .defaultSize(width: 760, height: 540)

        // The menu bar item is `StatusItemController`: a left click opens the window,
        // a right click shows a menu, which SwiftUI's `MenuBarExtra` cannot do.
    }

    // MARK: - Commands

    @CommandsBuilder
    private var commands: some Commands {
        SearchCommands()

        CommandGroup(after: .help) {
            Button("Privacy Policy") {
                NSWorkspace.shared.open(URL(string: "https://github.com/anguria-studio/Obolo/blob/main/docs/privacy.md")!)
            }
            Button("Open-Source Licenses…") {
                openWindow(id: OboloWindow.licenses)
            }
        }

        #if OBOLO_DIRECT
        CommandGroup(after: .appInfo) {
            CheckForUpdatesButton()
        }
        #endif

        CommandGroup(replacing: .newItem) {
            Button("New Subscription") { model.presentAdd() }
                .keyboardShortcut("n")
                .disabled(model.isFormPresented)
        }

        CommandGroup(replacing: .undoRedo) {
            Button("Undo Delete") { model.undoDelete() }
                .keyboardShortcut("z")
                .disabled(!model.canUndoDelete || model.isFormPresented)
        }

        CommandGroup(replacing: .importExport) {
            Group {
                #if OBOLO_MAIL_PREVIEW
                Button("Import…") { openImport() }
                    .keyboardShortcut("i", modifiers: [.command, .shift])
                #endif
                Button("Import CSV") { importCSV() }
                    .keyboardShortcut("i")
                Button("Export CSV") { exportCSV() }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
            }
            .disabled(model.isFormPresented)
        }

        CommandMenu("Subscription") {
            Button("Edit") { model.presentEdit(model.selectedID) }
                .keyboardShortcut("e")
                .disabled(model.selectedID == nil || model.isFormPresented)

            Button("Duplicate") { model.presentDuplicate(model.selectedID) }
            .keyboardShortcut("d")
            .disabled(model.selectedID == nil || model.isFormPresented)

            Divider()

            Button(fetchLogosTitle) {
                Task { await model.fetchMissingLogos() }
            }
            // Off while one is running, and off when there is nothing to fetch: every
            // row either has a logo already or has no address to look one up with. Off
            // too while Fetch logos is off on this Mac.
            .disabled(!model.canFetchLogos || model.isFetchingLogos || model.missingLogoCount == 0 || model.isFormPresented)

            Divider()

            Button("Delete") { model.pendingDelete = model.selectedID }
                .keyboardShortcut(.delete)
                .disabled(model.selectedID == nil || model.isFormPresented)
        }

        CommandGroup(after: .toolbar) {
            Group {
                Button("Home") { model.section = .overview }
                    .keyboardShortcut("1")
                Button("Upcoming") { model.section = .upcoming }
                    .keyboardShortcut("2")
                Button("Calendar") { model.section = .calendar }
                    .keyboardShortcut("3")
                Button("All Subscriptions") { model.section = .all }
                    .keyboardShortcut("4")
                Button("Needs Attention") { model.section = .attention }
                    .keyboardShortcut("5")
            }
            .disabled(model.isFormPresented)
        }
    }

    /// "Fetch Missing Logos" — or the count while a pass is running, because this is
    /// the only place the menu can say that something is happening.
    private var fetchLogosTitle: String {
        guard let progress = model.logoFetchProgress else { return "Fetch Missing Logos" }
        return "Fetching Logos (\(progress.done) of \(progress.total))"
    }

    // MARK: - CSV panels
    //
    // `ImportCoordinator` owns the open panel, the drop-on-window case and the error
    // alert; ⌘I is one of its three doors. The window is opened first because the
    // preview it presents is a sheet, and a sheet needs something to be a sheet on.

    private func importCSV() {
        MainWindowPresenter.present {
            openWindow(id: OboloWindow.main)
        }
        ImportCoordinator.chooseAndPreview(model: model)
    }

    private func exportCSV() {
        CSVExportPanel.run(model: model)
    }

    #if OBOLO_MAIL_PREVIEW
    /// File › Import…: the main window, on Import.
    private func openImport() {
        MainWindowPresenter.present {
            openWindow(id: OboloWindow.main)
        }
        model.openImport()
    }
    #endif
}

// MARK: - Wiring

/// What the main window does for the rest of the app: it answers the Shortcuts links
/// and the routes an App Intent, the status item or a clicked reminder asked for,
/// because opening a window takes `openWindow`, which only a scene has.
///
/// Launch work that a windowless login launch also needs (the services, the status
/// item) is done in `OboloApp.init` instead, which runs however the app was started.
private struct AppWiring: ViewModifier {
    let model: AppModel

    @Environment(\.openWindow) private var openWindow

    /// `.onOpenURL` takes the `studio.anguria.obolo://intent` URLs the Shortcuts
    /// actions open the app with. `OboloIntentLink.window`, which
    /// `MainWindowPresenter.open` sends when no window is open, parses to nothing: by
    /// then its route is already queued, and the link was only there to build this
    /// window. It is a scene method, so it belongs on a window
    /// scene's root — the only place this modifier is applied; the menu bar item is an
    /// AppKit status item, not a scene.
    func body(content: Content) -> some View {
        wired(content)
            .onOpenURL { url in
                guard let link = OboloIntentLink(url: url) else { return }
                OboloIntentRouter.shared.request(link.route)
            }
    }

    private func wired(_ content: Content) -> some View {
        content
            .onAppear { openFromIntent() }
            // Fires once now and again when `load()` answers, whichever order those
            // happen in: a route that arrived before the document waits for it.
            .task(id: model.isLoaded) { openFromIntent() }
            .onReceive(NotificationCenter.default.publisher(for: .oboloOpenIntentRoute)) { _ in
                openFromIntent()
            }
            .onChange(of: model.storeRecovery) { _, _ in
                openFromIntent()
            }
            .onChange(of: model.activeSheet?.id) { _, _ in
                openFromIntent()
            }
    }

    /// Opens a route that an App Intent, the status item or a clicked reminder
    /// requested before or after this scene appeared.
    private func openFromIntent() {
        // Wait for the real document. This prevents a cold-launch add action from
        // using the initial EUR template before the app loads the saved base currency.
        guard model.isLoaded, model.storeRecovery == nil else { return }

        while let route = OboloIntentRouter.shared.takePendingRoute(activeSheet: model.activeSheet) {
            switch route {
            case .home:
                model.closeSubscriptionDetail()
                OpenMainWindow(model: model, openWindow: openWindow)(section: .overview)
            case .upcoming:
                OpenMainWindow(model: model, openWindow: openWindow)(section: .upcoming)
            case .addSubscription(let prefill):
                OpenMainWindow(model: model, openWindow: openWindow)()
                model.presentAdd(prefill: prefill)
            case .subscription(let id):
                // A reminder for a subscription deleted since opens the window on the
                // screen behind any open detail: another subscription's detail would
                // read as the answer to the click.
                if model.subscription(id) != nil {
                    OpenMainWindow(model: model, openWindow: openWindow)(selecting: id)
                } else {
                    model.closeSubscriptionDetail()
                    OpenMainWindow(model: model, openWindow: openWindow)()
                }
            #if OBOLO_MAIL_PREVIEW
            case .importMail:
                OpenMainWindow(model: model, openWindow: openWindow)()
                model.openImport()
            #endif
            }
        }
    }
}
