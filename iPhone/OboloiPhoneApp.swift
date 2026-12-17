import CloudKit
import OboloCore
import OboloImport
import SwiftUI
import UserNotifications

@main
struct OboloiPhoneApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @UIApplicationDelegateAdaptor(CloudPushes.self) private var pushes

    // Both entry points use the same library, even when iOS wakes us before the first scene.
    private var library: PhoneLibrary { Self.sharedLibrary }
    private var reminders: PhoneReminders { Self.sharedReminders }
    fileprivate static let sharedLibrary = PhoneLibrary(
        store: Self.store,
        logoFetcher: Self.logoFetcher,
        rateService: Self.rateService,
        defaults: Self.libraryDefaults,
        sync: Self.sync,
        now: PhoneClock.now
    )

    fileprivate static let sharedReminders = PhoneReminders(center: Self.reminderCenter) { date in
        guard await Self.usesReminderCenter else { return }
        await ReminderBackgroundRefresh.update(earliest: date)
    }

    /// One per launch: each Home chart builds once, however often it is shown.
    @State private var buildLog = HomeBuildLog()
    @State private var importBackground = PhoneImportBackground()
    @State private var didStartImport = false

    private static let store: DocumentStore = {
        #if DEBUG
        if let fixture = PhoneFixture.requestedStore() { return fixture }
        #endif
        return DocumentStore(
            url: URL.applicationSupportDirectory
                .appending(path: DocumentStore.directoryName, directoryHint: .isDirectory)
                .appending(path: DocumentStore.fileName, directoryHint: .notDirectory)
        )
    }()

    private static var libraryDefaults: UserDefaults {
        #if DEBUG
        if UserDefaults.standard.string(forKey: "fixture") != nil, let defaults = UserDefaults(suiteName: "OboloFixtures") {
            defaults.removePersistentDomain(forName: "OboloFixtures")
            return defaults
        }
        #endif
        return .standard
    }

    private static var logoFetcher: (any LogoFetching)? {
        #if DEBUG
        if UserDefaults.standard.string(forKey: "fixture") != nil { return PhoneFixture.LogoStub() }
        #endif
        return nil
    }

    /// Fixtures never contact an iCloud account.
    private static var sync: PhoneSync? {
        #if DEBUG
        if UserDefaults.standard.string(forKey: "fixture") == "empty", UserDefaults.standard.bool(forKey: "offlineCloud") {
            return PhoneFixture.offlineSync(store: store)
        }
        if UserDefaults.standard.string(forKey: "fixture") != nil || UserDefaults.standard.string(forKey: "today") != nil { return nil }
        #endif
        let folder = URL.applicationSupportDirectory.appending(path: DocumentStore.directoryName, directoryHint: .isDirectory)
        guard let environment = CloudEnvironment.current else { return nil }
        return PhoneSync(
            environment: environment,
            deviceStore: DeviceStateStore(url: folder.appending(path: environment.deviceFileName, directoryHint: .notDirectory)),
            makeService: {
                return CloudKitSyncService(
                    stateStore: CloudSyncStateStore(url: folder.appending(path: environment.stateFileName, directoryHint: .notDirectory)),
                    libraryStore: store,
                    iconsDirectory: PhoneLogoFiles.standard.directory,
                    logos: LogoStore.shared
                )
            },
            onStart: { UIApplication.shared.registerForRemoteNotifications() }
        )
    }

    private static var usesReminderCenter: Bool {
        #if DEBUG
        if UserDefaults.standard.string(forKey: "fixture") != nil || UserDefaults.standard.string(forKey: "today") != nil {
            return false
        }
        #endif
        return true
    }

    private static var reminderCenter: any ReminderCenter {
        usesReminderCenter ? SystemReminderCenter() : NoReminderCenter()
    }

    init() {
        UNUserNotificationCenter.current().delegate = ReminderTaps.shared
        library.didApply = { [library, reminders] in
            reminders.reschedule { library.isLoaded && library.loadError == nil ? library.ledger : nil }
        }
    }

    private static var rateService: any RateFetching {
        #if DEBUG
        // A fixture, or a held clock, is a test: nothing is asked over the network.
        if UserDefaults.standard.string(forKey: "fixture") != nil || UserDefaults.standard.string(forKey: "today") != nil {
            return PhoneFixture.RatesStub()
        }
        #endif
        return RateService()
    }

    var body: some Scene {
        WindowGroup {
            PhoneRootView(model: library, reminders: reminders)
                .environment(\.homeBuildLog, buildLog)
                .task(id: scenePhase) {
                    guard scenePhase == .active else { return }
                    if !library.isLoaded { await library.load() }
                    if library.loadError == nil { library.readLogoPreference() }
                    startMailImportIfNeeded()
                }
                .onOpenURL { url in
                    // Startup prunes old batches. Do that before staging this launch's file.
                    startMailImportIfNeeded()
                    let staged = PhoneImportStaging.stage(urls: [url])
                    guard !staged.isEmpty else { return }
                    library.handleSharedImportURLs(staged)
                }
                .task {
                    // Another day or another time zone, with the app open.
                    for await _ in NotificationCenter.default.notifications(named: .NSSystemTimeZoneDidChange).map({ _ in () }) {
                        library.refreshLedger()
                    }
                }
                .task {
                    for await _ in NotificationCenter.default.notifications(named: .NSCalendarDayChanged).map({ _ in () }) {
                        library.refreshLedger()
                    }
                }
        }
        .backgroundTask(.appRefresh(ReminderBackgroundRefresh.identifier)) { [reminders] in
            guard await Self.usesReminderCenter else { return }
            await reminders.refill(from: Self.store)
        }
    }

    private static var usesStandardImportStore: Bool {
        #if DEBUG
        if UserDefaults.standard.string(forKey: "fixture") != nil { return false }
        #endif
        return true
    }

    private func startMailImportIfNeeded() {
        guard !didStartImport else { return }
        didStartImport = true
        PhoneImportStaging.pruneOldBatches()
        library.mailImport.isWindowVisible = {
            UIApplication.shared.applicationState == .active
        }
        library.mailImport.postNotice = { [reminders] state, notice, importOnScreen in
            Task { @MainActor in
                let allowed = reminders.permission == .allowed
                guard MailFinderPresentation.endNoticeDue(
                    ending: state,
                    isDemo: library.mailImport.finder.isDemo,
                    importOnScreen: importOnScreen,
                    appActive: UIApplication.shared.applicationState == .active,
                    notificationsAllowed: allowed
                ) else { return }
                let content = UNMutableNotificationContent()
                content.title = notice.title
                content.body = notice.body
                content.userInfo = [MailFinderPresentation.endNoticeKey: true]
                let request = UNNotificationRequest(
                    identifier: MailFinderPresentation.endNoticeKey, content: content, trigger: nil
                )
                try? await UNUserNotificationCenter.current().add(request)
            }
        }
        library.mailImport.clearDeliveredNotice = {
            UNUserNotificationCenter.current().removeDeliveredNotifications(
                withIdentifiers: [MailFinderPresentation.endNoticeKey]
            )
        }
        if Self.usesStandardImportStore {
            library.beginStandardMailImport()
        } else {
            library.beginMailImport()
        }
        importBackground.observe(library.mailImport) { [library] in
            library.mailImport.counts(library).found
        }
    }
}

final class CloudPushes: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        guard let notification = CKNotification(fromRemoteNotificationDictionary: userInfo) as? CKDatabaseNotification,
              notification.containerIdentifier == CloudKitSyncService.containerIdentifier,
              notification.databaseScope == .private,
              let sync = OboloiPhoneApp.sharedLibrary.sync else { return .noData }
        #if OBOLO_PHONE_DEV
        CloudSyncTrace.shared.log("push received: \(application.applicationState == .active ? "active" : "not active")")
        #endif
        switch await sync.receivePush(reminders: OboloiPhoneApp.sharedReminders) {
        case .newData: return .newData
        case .noData: return .noData
        case .failed: return .failed
        }
    }
}
