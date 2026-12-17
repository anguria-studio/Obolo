import CoreGraphics
import Foundation
import ImageIO
import os
import Testing
import UniformTypeIdentifiers

/// A site whose large icons are fully transparent must not end up as an empty tile, and
/// its real favicon must be found even when the page declares it behind a row of touch icons.
/// Everything is served by an in-process fixture: no request leaves the machine.
@Suite("Blank website icons", .serialized)
struct LogoBlankIconTests {

    private static let home = "https://service.example/"
    private static let deepFavicon = "https://service.example/content/dam/site/icon/favicon.ico"
    private static let touchSizes = [180, 167, 152, 144, 120, 114, 76]
    private static let wellKnown = [
        "https://service.example/apple-touch-icon.png",
        "https://service.example/apple-touch-icon-precomposed.png",
        "https://service.example/favicon.ico"
    ]

    private static func touchURL(_ size: Int) -> String {
        "https://service.example/assets/touch-\(size).png"
    }

    private static let firstSixTouchURLs: [String] = touchSizes.prefix(6).map(touchURL)

    private static let fallbackProbeRequests: [String] = {
        var requests: [String] = [home]
        requests.append(contentsOf: firstSixTouchURLs)
        requests.append(deepFavicon)
        requests.append(contentsOf: wellKnown)
        return requests
    }()

    private static let visibleTouchRequests: [String] = {
        var requests: [String] = [home]
        requests.append(contentsOf: firstSixTouchURLs)
        requests.append("https://service.example/favicon.ico")
        return requests
    }()

    /// Seven apple-touch-icons, largest first, then the one plain favicon at a deep path.
    private static let rowOfTouchIconsHTML: String = {
        let touch = touchSizes
            .map { #"<link rel="apple-touch-icon" sizes="\#($0)x\#($0)" href="/assets/touch-\#($0).png">"# }
            .joined(separator: "\n")
        return touch + "\n" + #"<link rel="icon" href="/content/dam/site/icon/favicon.ico">"#
    }()

    private func fetcher() -> LogoFetcher {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [BlankIconSiteFixture.self]
        return LogoFetcher(configuration: configuration)
    }

    @Test("Blank touch icons are skipped and the declared favicon past the limit is used")
    func blankTouchIconsFallBackToDeclaredFavicon() async throws {
        let favicon = try Self.visiblePNG(side: 24)
        var files = [Self.home: Data(Self.rowOfTouchIconsHTML.utf8)]
        for size in Self.touchSizes { files[Self.touchURL(size)] = try Self.transparentPNG(side: size) }
        files[Self.deepFavicon] = favicon
        BlankIconSiteFixture.serve(files)

        let result = await fetcher().fetchWithDarkVariant(domain: "service.example", allowGoogleFallback: false)

        #expect(result.logo == favicon)
        #expect(result.dark == nil)
        // The six largest touch icons, then the favicon; because 24 pixels is still small,
        // the well-known paths are probed after it (they 404 here).
        #expect(BlankIconSiteFixture.takeRequests() == Self.fallbackProbeRequests)
    }

    @Test("A guessed path's larger icon does not replace the declared favicon unless it is full size")
    func guessedPathDoesNotReplaceTheDeclaredFavicon() async throws {
        let favicon = try Self.visiblePNG(side: 24)
        var files = [Self.home: Data(Self.rowOfTouchIconsHTML.utf8)]
        for size in Self.touchSizes { files[Self.touchURL(size)] = try Self.transparentPNG(side: size) }
        files[Self.deepFavicon] = favicon
        // The server answers a well-known path with a default icon that is not the site's.
        files[Self.wellKnown[0]] = try Self.visiblePNG(side: 64, gray: 0.5)
        BlankIconSiteFixture.serve(files)
        let small = await fetcher().fetchWithDarkVariant(domain: "service.example", allowGoogleFallback: false)
        #expect(small.logo == favicon)
        _ = BlankIconSiteFixture.takeRequests()

        // A real touch icon at the well-known path still improves on a small favicon.
        let touch = try Self.visiblePNG(side: 180, gray: 0.5)
        files[Self.wellKnown[0]] = touch
        BlankIconSiteFixture.serve(files)
        let large = await fetcher().fetchWithDarkVariant(domain: "service.example", allowGoogleFallback: false)
        #expect(large.logo == touch)
        _ = BlankIconSiteFixture.takeRequests()

        // With nothing usable declared, a small icon at a well-known path is still taken.
        files[Self.deepFavicon] = try Self.transparentPNG(side: 24)
        let guessed = try Self.visiblePNG(side: 64, gray: 0.5)
        files[Self.wellKnown[0]] = guessed
        BlankIconSiteFixture.serve(files)
        let onlyGuess = await fetcher().fetchWithDarkVariant(domain: "service.example", allowGoogleFallback: false)
        #expect(onlyGuess.logo == guessed)
        _ = BlankIconSiteFixture.takeRequests()
    }

    @Test("A visible touch icon among the first six still wins, and the deep favicon is not requested")
    func visibleTouchIconWins() async throws {
        let visible = try Self.visiblePNG(side: 144)
        var files = [Self.home: Data(Self.rowOfTouchIconsHTML.utf8)]
        for size in Self.touchSizes { files[Self.touchURL(size)] = try Self.transparentPNG(side: size) }
        files[Self.touchURL(144)] = visible
        files[Self.deepFavicon] = try Self.visiblePNG(side: 24)
        BlankIconSiteFixture.serve(files)

        let result = await fetcher().fetchWithDarkVariant(domain: "service.example", allowGoogleFallback: false)

        #expect(result.logo == visible)
        // As before the change: the first six links, then only the conventional favicon,
        // because a large site icon is already in hand.
        #expect(BlankIconSiteFixture.takeRequests() == Self.visibleTouchRequests)
    }

    @Test("A blank dark-mode icon is skipped")
    func blankDarkIconIsSkipped() async throws {
        let logo = try Self.visiblePNG(side: 64)
        let visibleDark = try Self.visiblePNG(side: 64, gray: 0.9)
        let page = """
            <link rel="icon" sizes="64x64" href="/logo.png">
            <link rel="icon" media="(prefers-color-scheme: dark)" sizes="128x128" href="/dark-big.png">
            <link rel="icon" media="(prefers-color-scheme: dark)" sizes="64x64" href="/dark-small.png">
            """
        BlankIconSiteFixture.serve([
            Self.home: Data(page.utf8),
            "https://service.example/logo.png": logo,
            "https://service.example/dark-big.png": try Self.transparentPNG(side: 128),
            "https://service.example/dark-small.png": visibleDark
        ])
        let both = await fetcher().fetchWithDarkVariant(domain: "service.example", allowGoogleFallback: false)
        #expect(both.logo == logo)
        #expect(both.dark == visibleDark)
        _ = BlankIconSiteFixture.takeRequests()

        let onlyBlank = """
            <link rel="icon" sizes="64x64" href="/logo.png">
            <link rel="icon" media="(prefers-color-scheme: dark)" sizes="128x128" href="/dark-big.png">
            """
        BlankIconSiteFixture.serve([
            Self.home: Data(onlyBlank.utf8),
            "https://service.example/logo.png": logo,
            "https://service.example/dark-big.png": try Self.transparentPNG(side: 128)
        ])
        let blankOnly = await fetcher().fetchWithDarkVariant(domain: "service.example", allowGoogleFallback: false)
        #expect(blankOnly.logo == logo)
        #expect(blankOnly.dark == nil)
        _ = BlankIconSiteFixture.takeRequests()
    }

    @Test("A site whose every icon is blank gets no logo")
    func everythingBlank() async throws {
        var files = [Self.home: Data(Self.rowOfTouchIconsHTML.utf8)]
        for size in Self.touchSizes { files[Self.touchURL(size)] = try Self.transparentPNG(side: size) }
        files[Self.deepFavicon] = try Self.transparentPNG(side: 32)
        for url in Self.wellKnown { files[url] = try Self.transparentPNG(side: 180) }
        BlankIconSiteFixture.serve(files)

        let result = await fetcher().fetchWithDarkVariant(domain: "service.example", allowGoogleFallback: false)

        #expect(result.logo == nil)
        #expect(result.dark == nil)
        #expect(BlankIconSiteFixture.takeRequests() == Self.fallbackProbeRequests)
    }

    @Test("The shared check calls only a decodable, fully transparent image blank")
    func sharedBlankCheck() throws {
        #expect(LogoTransparency.isFullyTransparent(try Self.transparentPNG(side: 152)))
        #expect(LogoJudge.platform.isBlank(try Self.transparentPNG(side: 24)))
        #expect(!LogoTransparency.isFullyTransparent(try Self.onePixelPNG(side: 32)))
        #expect(!LogoTransparency.isFullyTransparent(try Self.visiblePNG(side: 24)))
        #expect(!LogoTransparency.isFullyTransparent(try Self.opaquePNGWithoutAlpha(side: 24)))
        #expect(!LogoTransparency.isFullyTransparent(Data([0x00, 0x01, 0x02, 0x03, 0x04])))
        #expect(!LogoTransparency.isFullyTransparent(Data()))
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24"><rect width="24" height="24" fill="none"/></svg>"#
        #expect(!LogoTransparency.isFullyTransparent(Data(svg.utf8)))
    }

    // MARK: - Synthetic images

    private struct ImageError: Error {}

    private static func rgbaContext(side: Int, alpha: CGImageAlphaInfo = .premultipliedLast) throws -> CGContext {
        guard let context = CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: alpha.rawValue
        ) else { throw ImageError() }
        return context
    }

    private static func png(_ context: CGContext) throws -> Data {
        guard let image = context.makeImage() else { throw ImageError() }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { throw ImageError() }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw ImageError() }
        return data as Data
    }

    /// Every pixel fully transparent.
    private static func transparentPNG(side: Int) throws -> Data {
        let context = try rgbaContext(side: side)
        context.clear(CGRect(x: 0, y: 0, width: side, height: side))
        return try png(context)
    }

    /// A full-bleed opaque square: visible, and without clear margins, so no platform
    /// judge calls it a clear mark.
    private static func visiblePNG(side: Int, gray: CGFloat = 0.2) throws -> Data {
        let context = try rgbaContext(side: side)
        context.setFillColor(CGColor(red: gray, green: 0.4, blue: 0.7, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return try png(context)
    }

    /// Transparent but for a single opaque pixel.
    private static func onePixelPNG(side: Int) throws -> Data {
        let context = try rgbaContext(side: side)
        context.clear(CGRect(x: 0, y: 0, width: side, height: side))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: side / 2, y: side / 2, width: 1, height: 1))
        return try png(context)
    }

    /// No alpha channel at all.
    private static func opaquePNGWithoutAlpha(side: Int) throws -> Data {
        let context = try rgbaContext(side: side, alpha: .noneSkipLast)
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return try png(context)
    }
}

/// Serves the files a test registers and a 404 for anything else, recording every URL asked for.
private final class BlankIconSiteFixture: URLProtocol, @unchecked Sendable {
    private struct State {
        var files: [String: Data] = [:]
        var requests: [String] = []
    }

    private static let state = OSAllocatedUnfairLock(initialState: State())

    static func serve(_ files: [String: Data]) {
        state.withLock { $0 = State(files: files) }
    }

    static func takeRequests() -> [String] {
        state.withLock { state in
            defer { state.requests.removeAll() }
            return state.requests
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        let body = Self.state.withLock { state -> Data? in
            state.requests.append(url.absoluteString)
            return state.files[url.absoluteString]
        }
        let isPage = url.absoluteString == "https://service.example/"
        let response = HTTPURLResponse(
            url: url, statusCode: body == nil ? 404 : 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": isPage || body == nil ? "text/html" : "image/png"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if let body { client?.urlProtocol(self, didLoad: body) }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
