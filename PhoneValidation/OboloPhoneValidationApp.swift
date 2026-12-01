import SwiftUI
import UIKit

@main
struct OboloPhoneValidationApp: App {
    @UIApplicationDelegateAdaptor(PhoneValidationAppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase

    /// Each zone's own library, token and backups.
    #if OBOLO_VALIDATION_5B
    private static let folder = "OboloPhoneValidation5b"
    #else
    private static let folder = "OboloPhoneValidation"
    #endif

    @State private var model = PhoneSyncModel(
        rootDirectory: URL.applicationSupportDirectory.appending(path: Self.folder, directoryHint: .isDirectory)
    )

    var body: some Scene {
        WindowGroup {
            PhoneValidationView(model: model)
                .task { await model.load() }
                .onChange(of: scenePhase) { _, phase in
                    guard phase == .active else { return }
                    CloudSyncTrace.shared.log("app active")
                    model.appBecameActive()
                }
        }
    }
}

final class PhoneValidationAppDelegate: NSObject, UIApplicationDelegate, ObservableObject {
    @Published private(set) var pushStatus = "Registering"

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // CKSyncEngine listens for its CloudKit pushes. Register for silent delivery.
        application.registerForRemoteNotifications()
        return true
    }

    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        CloudSyncTrace.shared.log("push received: \(application.applicationState == .active ? "active" : "not active")")
        try? await Task.sleep(for: .seconds(15))
        return .newData
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        pushStatus = "Registered"
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) {
        pushStatus = error.localizedDescription
    }
}
