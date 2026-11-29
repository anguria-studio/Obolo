import OboloCore
import SwiftUI

@main
struct OboloiPhoneApp: App {
    @State private var library = PhoneLibrary(
        store: DocumentStore(
            url: URL.applicationSupportDirectory
                .appending(path: DocumentStore.directoryName, directoryHint: .isDirectory)
                .appending(path: DocumentStore.fileName, directoryHint: .notDirectory)
        )
    )

    var body: some Scene {
        WindowGroup {
            PhoneSubscriptionsView(model: library)
                .task { await library.load() }
        }
    }
}
