import SwiftUI
import UIKit

@main
struct OboloPhoneValidationApp: App {
    @UIApplicationDelegateAdaptor(PhoneValidationAppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var model = PhoneSyncModel(
        rootDirectory: URL.applicationSupportDirectory.appending(path: "OboloPhoneValidation", directoryHint: .isDirectory)
    )

    var body: some Scene {
        WindowGroup {
            PhoneValidationView(model: model)
                .task { await model.load() }
                .onChange(of: scenePhase) { _, phase in if phase == .active { model.appBecameActive() } }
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

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        pushStatus = "Registered"
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) {
        pushStatus = error.localizedDescription
    }
}
