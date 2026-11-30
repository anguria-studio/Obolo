import OboloCore
import SwiftUI

@main
struct OboloiPhoneApp: App {
    @State private var library = PhoneLibrary(
        store: DocumentStore(
            url: URL.applicationSupportDirectory
                .appending(path: DocumentStore.directoryName, directoryHint: .isDirectory)
                .appending(path: DocumentStore.fileName, directoryHint: .notDirectory)
        ),
        now: PhoneClock.now
    )

    /// One per launch: each Home chart builds once, however often it is shown.
    @State private var buildLog = HomeBuildLog()

    var body: some Scene {
        WindowGroup {
            PhoneRootView(model: library)
                .environment(\.homeBuildLog, buildLog)
                .task { await library.load() }
        }
    }
}
