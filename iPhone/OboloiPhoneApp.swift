import OboloCore
import SwiftUI
import UserNotifications

@main
struct OboloiPhoneApp: App {
    #if OBOLO_PHONE_DEV
    @UIApplicationDelegateAdaptor(TracedPushes.self) private var pushes
    #endif
    @State private var library = PhoneLibrary(
        store: Self.store,
        logoFetcher: Self.logoFetcher,
        rateService: Self.rateService,
        sync: Self.sync,
        now: PhoneClock.now
    )

    @State private var reminders = PhoneReminders(center: Self.reminderCenter)

    /// One per launch: each Home chart builds once, however often it is shown.
    @State private var buildLog = HomeBuildLog()

    private static var store: DocumentStore {
        #if DEBUG
        if let fixture = PhoneFixture.requestedStore() { return fixture }
        #endif
        return DocumentStore(
            url: URL.applicationSupportDirectory
                .appending(path: DocumentStore.directoryName, directoryHint: .isDirectory)
                .appending(path: DocumentStore.fileName, directoryHint: .notDirectory)
        )
    }

    private static var logoFetcher: any LogoFetching {
        #if DEBUG
        if UserDefaults.standard.string(forKey: "fixture") != nil { return PhoneFixture.LogoStub() }
        #endif
        return LogoFetcher()
    }

    /// None in a fixture, or under a held clock: iCloud is not asked for a test.
    private static var sync: PhoneSync? {
        #if DEBUG
        if UserDefaults.standard.string(forKey: "fixture") != nil || UserDefaults.standard.string(forKey: "today") != nil { return nil }
        #endif
        let folder = URL.applicationSupportDirectory.appending(path: DocumentStore.directoryName, directoryHint: .isDirectory)
        let environment = CloudEnvironment.current
        return PhoneSync(
            environment: environment,
            deviceStore: DeviceStateStore(url: folder.appending(path: DeviceStateStore.fileName, directoryHint: .notDirectory)),
            makeService: {
                // Without an environment to sync in, `PhoneSync` never gets here.
                guard let environment else { return DisabledCloudSyncService() }
                return CloudKitSyncService(
                    stateStore: CloudSyncStateStore(url: folder.appending(path: environment.stateFileName, directoryHint: .notDirectory)),
                    iconsDirectory: PhoneLogoFiles.standard.directory
                )
            },
            onStart: { UIApplication.shared.registerForRemoteNotifications() }
        )
    }

    private static var reminderCenter: any ReminderCenter {
        #if DEBUG
        if UserDefaults.standard.string(forKey: "fixture") != nil || UserDefaults.standard.string(forKey: "today") != nil {
            return NoReminderCenter()
        }
        #endif
        return SystemReminderCenter()
    }

    init() {
        UNUserNotificationCenter.current().delegate = ReminderTaps.shared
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
                .task {
                    library.didApply = { [library, reminders] in
                        reminders.reschedule { library.isLoaded && library.loadError == nil ? library.ledger : nil }
                    }
                    await library.load()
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
    }
}

#if OBOLO_PHONE_DEV
/// Only notes that a push came: the sync engine listens for its own. The wait gives its fetch
/// the time the system allows a push that wakes the app.
final class TracedPushes: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        CloudSyncTrace.shared.log("push received: \(application.applicationState == .active ? "active" : "not active")")
        try? await Task.sleep(for: .seconds(15))
        return .newData
    }
}
#endif
