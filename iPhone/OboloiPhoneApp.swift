import OboloCore
import SwiftUI

@main
struct OboloiPhoneApp: App {
    @State private var library = PhoneLibrary(
        store: Self.store,
        logoFetcher: Self.logoFetcher,
        now: PhoneClock.now
    )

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

    var body: some Scene {
        WindowGroup {
            PhoneRootView(model: library)
                .environment(\.homeBuildLog, buildLog)
                .task { await library.load() }
        }
    }
}
