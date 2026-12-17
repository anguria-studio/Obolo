import CoreGraphics
import Foundation
import ImageIO
import OboloCore
import os
import Testing

@MainActor
@Suite("Logos on the phone", .serialized)
struct PhoneLogoTests {
    // MARK: Pixels

    /// A circle with clear margins, or a full square.
    nonisolated static func png(_ size: Int, isMark: Bool = true) -> Data {
        let context = CGContext(
            data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(red: 0.9, green: 0.5, blue: 0.2, alpha: 1)
        let frame = CGRect(x: 0, y: 0, width: size, height: size)
        if isMark { context.fillEllipse(in: frame.insetBy(dx: CGFloat(size) / 5, dy: CGFloat(size) / 5)) } else { context.fill(frame) }
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    @Test("An image is kept at 256 pixels at most, and not at all under 24")
    func sizes() {
        for (side, kept) in [(23, nil), (24, 24), (180, 180), (256, 256), (900, 256)] as [(Int, Int?)] {
            let png = PhoneLogoPixels.png(Self.png(side))
            #expect(png.flatMap(PhoneLogoPixels.side) == kept)
        }
        #expect(PhoneLogoPixels.png(Data("<html>".utf8)) == nil && PhoneLogoPixels.side(Data()) == nil)
    }

    @Test("A mark has clear margins and reads; a tile does not")
    func marks() {
        #expect(PhoneLogoPixels.isClearMark(Self.png(128), onDark: true))
        #expect(PhoneLogoPixels.isClearMark(Self.png(128), onDark: false))
        #expect(!PhoneLogoPixels.isClearMark(Self.png(128, isMark: false), onDark: false))
    }

    @Test("Files are named after their subscription, and no other name reaches a path")
    func files() throws {
        let folder = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = PhoneLogoFiles(directory: folder), id = UUID()
        let name = try #require(files.store(Self.png(64), dark: Self.png(48), for: id))
        #expect(name == "\(id.uuidString).png")
        let exists = { (url: URL?) in url.map { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) } ?? false }
        #expect(exists(files.url(name)) && exists(files.darkURL(besideLogo: name)))
        // A new logo without a dark version drops the old one's.
        #expect(files.store(Self.png(64), dark: nil, for: id) == name && !exists(files.darkURL(besideLogo: name)))
        #expect(files.store(Self.png(20), dark: nil, for: UUID()) == nil)
        for bad in ["../obolo.json", "a/b.png", "x.png", ""] { #expect(files.url(bad) == nil && files.darkURL(besideLogo: bad) == nil) }
        files.delete(name)
        #expect(!exists(files.url(name)))
    }

    // MARK: When a lookup may start

    private func draft(_ website: String, icon: Icon = .initial) -> SubscriptionDraft {
        SubscriptionDraft(
            Subscription(name: "S", icon: icon, categoryID: Category.fallbackID, price: 1, currency: "EUR", cycle: .monthly,
                         website: website, createdAt: DocumentStore.storedDate(.now)),
            isNew: false
        )
    }

    private func typed(_ website: String, icon: Icon = .initial, account: String = "") -> SubscriptionDraft {
        var draft = draft("", icon: icon)
        draft.websiteText = website
        draft.manageURLText = account
        return draft
    }

    @Test("Only when the domain changed, and never over an icon chosen by hand")
    func rules() async {
        let fetcher = StubFetcher(logo: Self.png(128))
        let form = FormLogo(fetcher: fetcher, original: draft("netflix.com").subscription())
        // Not while there is nothing to ask, or the domain is the stored one's.
        for website in ["", "netf", "netflix.com", "https://www.netflix.com/browse"] { form.websiteSettled(typed(website)) }
        for icon in [Icon.letter(.blue), .emoji("x"), .symbol("star")] { form.websiteSettled(typed("spotify.com", icon: icon)) }
        // An account page is not the website.
        form.websiteSettled(typed("", account: "https://spotify.com/account"))
        await form.lookup?.value
        #expect(fetcher.asked.isEmpty && form.state == .idle)

        form.websiteSettled(typed("spotify.com"))
        #expect(form.isFetching(typed("spotify.com")) && form.title("spotify.com") == "Fetching")
        form.websiteSettled(typed("www.spotify.com"))
        await form.lookup?.value
        #expect(fetcher.asked == ["spotify.com"] && fetcher.usedGoogle == [false])
        #expect(form.logo(for: typed("spotify.com"))?.domain == "spotify.com")
        #expect(form.title("spotify.com") == "Fetch again" && form.title("other.com") == "Fetch")
        // Not for another website, nor over a letter.
        #expect(form.logo(for: typed("other.com")) == nil && form.logo(for: typed("spotify.com", icon: .letter(.rose))) == nil)
        // The same one is not asked again by itself; Fetch always asks.
        form.websiteSettled(typed("spotify.com"))
        await form.lookup?.value
        #expect(fetcher.asked.count == 1)
        form.fetch("spotify.com")
        await form.lookup?.value
        #expect(fetcher.asked.count == 2)
    }

    @Test("Fetch again, then Save: the save waits for the new logo, and doesn't apply the same one twice")
    func fetchAgainThenSave() async {
        let first = Self.png(128), second = Self.png(200)
        let form = FormLogo(fetcher: StubFetcher(logo: first, later: second), original: nil)
        form.fetch("spotify.com")
        await form.lookup?.value
        let saved = form.logo(for: typed("spotify.com"))
        #expect(saved?.logo == first && form.lookupUnderWay(for: typed("spotify.com")) == nil)
        #expect(form.foundLater(for: typed("spotify.com"), saved: saved) == nil)
        // Fetch again: the earlier logo goes in with the save, and the lookup is still waited for.
        form.fetch("spotify.com")
        #expect(form.logo(for: typed("spotify.com")) == saved)
        let pending = form.lookupUnderWay(for: typed("spotify.com"))
        #expect(pending != nil)
        await pending?.value
        #expect(form.foundLater(for: typed("spotify.com"), saved: saved)?.logo == second)
    }

    @Test("A failed lookup keeps the letter, and says so in the panel only")
    func failure() async {
        for answer in [nil, Self.png(16), Data("<html>".utf8)] {
            let form = FormLogo(fetcher: StubFetcher(logo: answer), original: nil)
            #expect(form.note(nil).text == "Add a website to fetch its logo")
            #expect(form.note("a.com") == ("Without a logo, the letter is used.", false))
            form.websiteSettled(typed("a.com"))
            await form.lookup?.value
            #expect(form.logo(for: typed("a.com")) == nil && form.note("a.com") == ("Nothing found on this site", true))
            #expect(form.title("a.com") == "Try again" && form.title("b.com") == "Fetch")
        }
    }

    @Test("Closing the form stops a lookup")
    func cancelled() async {
        let form = FormLogo(fetcher: StubFetcher(logo: Self.png(128), isSlow: true), original: nil)
        form.websiteSettled(typed("a.com"))
        form.cancel()
        await form.lookup?.value
        #expect(form.found == nil)
    }

    // MARK: Saving

    @Test("A logo is written with the subscription, replaced by a letter, and not left behind")
    func saving() async throws {
        let (model, files, folder) = try await library()
        defer { try? FileManager.default.removeItem(at: folder) }
        var draft = model.newDraft()
        draft.name = "S"
        draft.priceText = "1"
        draft.websiteText = "a.com"
        let found = FormLogo.Found(domain: "a.com", logo: Self.png(300), dark: nil)
        let saved = try await model.save(draft, logo: found)
        let name = PhoneLogoFiles.filename(for: saved.id)
        #expect(saved.icon == .image(name) && (try? Data(contentsOf: #require(files.url(name)))).flatMap(PhoneLogoPixels.side) == 256)

        var letter = model.editDraft(saved)
        letter.icon = .letter(.rose)
        _ = try await model.save(letter, replacing: saved)
        #expect(!FileManager.default.fileExists(atPath: files.url(name)!.path(percentEncoded: false)))
        // One that arrives late does not replace it, nor one for another website.
        await model.applyLogo(found, to: saved.id)
        #expect(model.subscription(saved.id)?.icon == .letter(.rose))
        var plain = model.editDraft(model.subscription(saved.id)!)
        plain.icon = .initial
        let back = try await model.save(plain, replacing: model.subscription(saved.id))
        await model.applyLogo(.init(domain: "b.com", logo: Self.png(64), dark: nil), to: saved.id)
        #expect(model.subscription(saved.id)?.icon == .initial)

        // It arrives while the form is open again: the edit keeps it.
        var edit = model.editDraft(back)
        edit.notes = "x"
        await model.applyLogo(found, to: saved.id)
        #expect(model.subscription(saved.id)?.icon == .image(name))
        let edited = try await model.save(edit, replacing: back)
        #expect(edited.icon == .image(name) && edited.notes == "x")
        await model.applyLogo(found, to: UUID())
    }

    @Test("A duplicate receives its new website's logo after Save without changing the original")
    func duplicatePendingLogo() async throws {
        let fetcher = SuspendedLookup()
        let (model, files, folder) = try await library(fetcher: fetcher)
        defer { try? FileManager.default.removeItem(at: folder) }
        await model.setFetchLogos(true)?.value
        let oldLogo = Self.png(64), newLogo = Self.png(96)
        let source = try await model.save(draft("old.com"), logo: .init(domain: "old.com", logo: oldLogo, dark: nil))
        var copy = model.editDraft(model.duplicate(source))
        copy.websiteText = "new.com"
        let form = FormLogo(fetcher: model.logoFetcher, original: source)
        form.websiteSettled(copy)
        let pending = try #require(form.lookupUnderWay(for: copy))
        var started = fetcher.started.stream.makeAsyncIterator()
        _ = await started.next()
        let withSave = form.logo(for: copy)
        let saved = try await model.save(copy, copying: source, logo: withSave)
        let store = LogoStore(directory: files.directory)
        #expect(saved.icon != copy.icon)
        #expect(try store.containsArrivedImage(oldLogo, for: saved.id))

        await fetcher.release(logo: newLogo)
        await pending.value
        let found = try #require(form.foundLater(for: copy, saved: withSave))
        #expect(await model.applyFormLogo(found, to: saved, from: copy, replacing: nil))
        #expect(try store.containsArrivedImage(newLogo, for: saved.id))
        #expect(try store.containsArrivedImage(oldLogo, for: source.id))
    }

    @Test("Allow after iCloud fills only the missing dark variants and skips the open editor")
    func lateOptIn() async throws {
        let fetcher = StubFetcher(logo: Self.png(64), dark: Self.png(48))
        let (model, files, folder) = try await library(fetcher: fetcher)
        defer { try? FileManager.default.removeItem(at: folder) }
        let edited = try await model.save(draft("old.com"))
        var edit = model.editDraft(edited)
        edit.websiteText = "new.com"
        let synced = try await model.save(draft("synced.com"))
        let complete = try await model.save(draft("complete.com"), logo: .init(domain: "complete.com", logo: Self.png(64), dark: Self.png(48)))
        let missing = try await model.save(draft("missing.com"))
        await model.applyLogo(.init(domain: "synced.com", logo: Self.png(64), dark: nil), to: synced.id)
        model.logoDidArrive(for: synced.id)
        #expect(model.arrivedLogosTask == nil && fetcher.asked.isEmpty)

        await model.setFetchLogos(true, excluding: edited.id)?.value
        await model.arrivedLogosTask?.value
        #expect(fetcher.asked == ["missing.com"] && fetcher.darkRequests == ["synced.com"])
        #expect(files.hasDark(besideLogo: PhoneLogoFiles.filename(for: synced.id)))
        #expect(files.hasDark(besideLogo: PhoneLogoFiles.filename(for: complete.id)))
        #expect(files.has(PhoneLogoFiles.filename(for: missing.id)))
        #expect(model.subscription(edited.id) == edited)
        let saved = try await model.save(edit, replacing: edited)
        #expect(saved.icon == .initial && saved.website == "new.com")
    }

    @Test("A website edit discards only the old site's download", arguments: [false, true])
    func changedWebsite(hasReplacement: Bool) async throws {
        let (model, files, folder) = try await library()
        defer { try? FileManager.default.removeItem(at: folder) }
        let stored = try await model.save(draft("old.com"))
        var edit = model.editDraft(stored)
        edit.websiteText = "new.com"
        await model.applyLogo(.init(domain: "old.com", logo: Self.png(64), dark: nil), to: stored.id)
        let replacement = FormLogo.Found(domain: "new.com", logo: Self.png(96), dark: nil)
        let saved = try await model.save(edit, replacing: stored, logo: hasReplacement ? replacement : nil)
        let filename = PhoneLogoFiles.filename(for: stored.id)
        #expect(saved.icon == (hasReplacement ? .image(filename) : .initial))
        #expect(files.has(filename) == hasReplacement)
        if hasReplacement {
            #expect(try LogoStore(directory: files.directory).containsArrivedImage(replacement.logo, for: stored.id))
        }
    }

    @Test("Turning logo fetching back on starts a new pass while the old lookup drains")
    func restart() async throws {
        let fetcher = SuspendedLookup()
        let (model, files, folder) = try await library(fetcher: fetcher)
        defer { try? FileManager.default.removeItem(at: folder) }
        let stored = try await model.save(draft("example.com"))
        let first = try #require(model.setFetchLogos(true))
        var started = fetcher.started.stream.makeAsyncIterator()
        _ = await started.next()
        model.setFetchLogos(false)
        #expect(model.logoFetchProgress == nil)
        await model.setFetchLogos(true)?.value
        #expect(files.has(PhoneLogoFiles.filename(for: stored.id)))
        await fetcher.release()
        await first.value
        #expect(model.logoFetchResult == "Fetched 1 logo." && model.logoFetchProgress == nil)
    }

    private actor SuspendedLookup: LogoFetching {
        let started = AsyncStream<Void>.makeStream()
        private var calls = 0
        private var wait: CheckedContinuation<Data?, Never>?

        func fetchWithDarkVariant(domain: String, allowGoogleFallback: Bool) async -> (logo: Data?, dark: Data?) {
            calls += 1
            if calls == 1 {
                let logo = await withCheckedContinuation {
                    wait = $0
                    started.continuation.yield(())
                }
                return (logo, nil)
            }
            return (PhoneLogoTests.png(64), nil)
        }

        func release(logo: Data? = nil) { wait?.resume(returning: logo) }
        func fetchDarkVersion(domain: String) async -> Data? { nil }
    }

    private func library(fetcher: any LogoFetching = StubFetcher(logo: nil)) async throws -> (PhoneLibrary, PhoneLogoFiles, URL) {
        let folder = temporaryDirectory()
        let files = PhoneLogoFiles(directory: folder.appending(path: "Icons", directoryHint: .isDirectory))
        let model = PhoneLibrary(
            store: DocumentStore(url: folder.appending(path: DocumentStore.fileName)), logos: files, logoFetcher: fetcher,
            rateService: RatesOffline(), defaults: UserDefaults(suiteName: UUID().uuidString)!
        )
        await model.load()
        return (model, files, folder)
    }

    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    }

    // MARK: The network, stubbed

    @Test("The phone asks the website and the host it names, and never Google")
    func hosts() async {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LogoSite.self]
        let fetcher = LogoFetcher(configuration: configuration)
        // Even if a synced setting were to allow it.
        for allowed in [false, true] {
            LogoSite.page = #"<link rel="icon" href="https://assets.example/icon.png">"#
            LogoSite.images = [:]
            let found = await fetcher.fetchWithDarkVariant(domain: "service.example", allowGoogleFallback: allowed)
            #expect(found.logo == nil && found.dark == nil)
            let asked = LogoSite.take()
            #expect(Set(asked.compactMap { $0.url?.host() }) == ["service.example", "assets.example"])
            #expect(asked.allSatisfy { $0.url?.scheme == "https" && $0.httpMethod == "GET" && $0.value(forHTTPHeaderField: "Cookie") == nil })
            #expect(asked.allSatisfy { $0.value(forHTTPHeaderField: "User-Agent")?.contains("iPhone") == true })
        }
    }

    @Test("It keeps the largest clear mark, and stops reading past its caps")
    func choice() async {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LogoSite.self]
        let fetcher = LogoFetcher(configuration: configuration)
        LogoSite.page = """
            <link rel="icon" sizes="32x32" href="/small.png"><link rel="apple-touch-icon" href="/mark.png">
            <link rel="icon" media="(prefers-color-scheme: dark)" href="/dark.png">
            """
        LogoSite.images = ["/small.png": Self.png(32), "/mark.png": Self.png(180), "/dark.png": Self.png(128)]
        let found = await fetcher.fetchWithDarkVariant(domain: "service.example", allowGoogleFallback: false)
        #expect(found.logo.flatMap(PhoneLogoPixels.side) == 180 && found.dark.flatMap(PhoneLogoPixels.side) == 128)
        _ = LogoSite.take()
        // More than two megabytes: cut off, and so not an image worth keeping.
        LogoSite.page = #"<link rel="icon" href="/huge.png">"#
        LogoSite.images = ["/huge.png": Data(repeating: 0x41, count: 3 * 1024 * 1024)]
        let huge = await fetcher.fetchWithDarkVariant(domain: "service.example", allowGoogleFallback: false)
        #expect(huge.logo == nil)
        _ = LogoSite.take()
        // Not a domain: nothing is asked.
        _ = await fetcher.fetchWithDarkVariant(domain: "netf", allowGoogleFallback: false)
        #expect(LogoSite.take().isEmpty)
    }
}

/// Answers with what it was given, and notes what it was asked.
private final class StubFetcher: LogoFetching {
    private let logo: Data?
    private let dark: Data?
    private let darkLog = OSAllocatedUnfairLock(initialState: [String]())
    var darkRequests: [String] { darkLog.withLock { $0 } }
    private let later: Data?
    private let isSlow: Bool
    private let log = OSAllocatedUnfairLock(initialState: [(String, Bool)]())

    /// `later` answers every lookup after the first.
    init(logo: Data?, later: Data? = nil, isSlow: Bool = false, dark: Data? = nil) {
        self.logo = logo
        self.dark = dark
        self.later = later
        self.isSlow = isSlow
    }

    var asked: [String] { log.withLock { $0.map(\.0) } }
    var usedGoogle: [Bool] { log.withLock { Array(Set($0.map(\.1))) } }

    func fetchWithDarkVariant(domain: String, allowGoogleFallback: Bool) async -> (logo: Data?, dark: Data?) {
        let isFirst = log.withLock {
            $0.append((domain, allowGoogleFallback))
            return $0.count == 1
        }
        if isSlow { try? await Task.sleep(for: .seconds(5)) }
        return (isFirst ? logo : later ?? logo, nil)
    }

    func fetchDarkVersion(domain: String) async -> Data? {
        darkLog.withLock { $0.append(domain) }
        return dark
    }
}

/// A site that opens no connection.
private final class LogoSite: URLProtocol, @unchecked Sendable {
    private struct State {
        var page = ""
        var images: [String: Data] = [:]
        var requests: [URLRequest] = []
    }

    private static let state = OSAllocatedUnfairLock(initialState: State())

    static var page: String {
        get { state.withLock(\.page) }
        set { state.withLock { $0.page = newValue } }
    }

    static var images: [String: Data] {
        get { state.withLock(\.images) }
        set { state.withLock { $0.images = newValue } }
    }

    static func take() -> [URLRequest] {
        state.withLock { state in
            defer { state.requests.removeAll() }
            return state.requests
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.state.withLock { $0.requests.append(request) }
        let url = request.url!
        let isPage = url.path() == "/" || url.path().isEmpty
        let body = isPage ? Data(Self.page.utf8) : Self.images[url.path()]
        let response = HTTPURLResponse(
            url: url, statusCode: body == nil ? 404 : 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": isPage ? "text/html" : "image/png"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if let body { client?.urlProtocol(self, didLoad: body) }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
