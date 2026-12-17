import CoreGraphics
import Foundation
import ImageIO
import OboloCore

/// The sizes a logo is judged and kept by, on every device.
enum LogoRules {
    /// The largest side a stored logo is kept at, in pixels.
    static let maximumDimension = 256
    /// Below this an "icon" is a tracking pixel, a spacer GIF, or a 16-pixel favicon that
    /// would be a smear.
    static let minimumDimension = 24
}

/// How a platform reads an image it was sent: each decodes with its own frameworks.
struct LogoJudge: Sendable {
    /// The larger side of the image, in pixels; `nil` when it is not one.
    let side: @Sendable (Data) -> Int?
    /// A mark with clear margins that reads on its own: on the dark surface, or on either.
    let isClearMark: @Sendable (_ data: Data, _ onDark: Bool) -> Bool
    /// An image with nothing to see: every pixel fully transparent. Such a file is
    /// skipped like one that is too small, whatever size it declares.
    let isBlank: @Sendable (Data) -> Bool

    init(
        side: @escaping @Sendable (Data) -> Int?,
        isClearMark: @escaping @Sendable (_ data: Data, _ onDark: Bool) -> Bool,
        isBlank: @escaping @Sendable (Data) -> Bool = LogoTransparency.isFullyTransparent
    ) {
        self.side = side
        self.isClearMark = isClearMark
        self.isBlank = isBlank
    }
}

/// Whether an image's bytes decode to nothing visible, read with ImageIO and CoreGraphics
/// alone so every device answers the same way.
enum LogoTransparency {
    /// The largest side the pixels are inspected at. A larger image is scaled down to it
    /// first; a mark that vanishes at this size would not show in a tile either.
    private static let inspectedSide = 256

    /// `true` when `data` is an image ImageIO can decode and no pixel of its largest frame
    /// (for an `.ico` or any multi-frame file, the frame with the most pixels) has any
    /// opacity. An image without an alpha channel is never blank, and neither are bytes
    /// ImageIO cannot decode, such as an SVG: this answers "is this decodable image fully
    /// transparent" and nothing more.
    static func isFullyTransparent(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { return false }

        var largest = 0
        var largestPixels = 0
        for index in 0..<count {
            guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
                  let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
                  let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
            else { continue }
            if width * height > largestPixels {
                largest = index
                largestPixels = width * height
            }
        }

        guard let image = CGImageSourceCreateImageAtIndex(source, largest, nil) else { return false }
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return false
        default: break
        }

        let scale = min(1, Double(inspectedSide) / Double(max(image.width, image.height, 1)))
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        guard let context = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return false }
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        guard let pixels = context.data else { return false }
        let bytes = pixels.bindMemory(to: UInt8.self, capacity: width * height * 4)
        for pixel in 0..<(width * height) where bytes[pixel * 4 + 3] > 0 {
            return false
        }
        return true
    }
}

/// What the app asks of `LogoFetcher`, so a test can answer without a network.
protocol LogoFetching: Sendable {
    func fetchWithDarkVariant(domain: String, allowGoogleFallback: Bool) async -> (logo: Data?, dark: Data?)
    func fetchDarkVersion(domain: String) async -> Data?
}

/// Fetches a subscription website's home page, its declared icon URLs (which may
/// point to another host), and conventional icon paths. The direct-download edition
/// can also ask Google for a missing or small icon.
///
/// Saving a form, importing subscriptions or manually fetching logos can start a
/// lookup. Existing and newly synced logos can also trigger a dark-icon lookup.
actor LogoFetcher: LogoFetching {

    /// Big enough for the largest place a logo is drawn: the Detail header's 52-point
    /// `SubscriptionIcon` (`SubscriptionDetail`), which on a 2× display — the highest
    /// backing scale a Mac has — is 104 pixels. 120 clears that with a little to spare.
    /// Reaching it with a clear mark stops the search. An opaque touch icon can meet
    /// the size target while a later site link provides a cleaner mark.
    private static let goodEnough = 120
    private static let fullSize = 104

    /// A page can be any size; only the `<head>` is of interest and it is always near
    /// the front.
    private static let htmlByteCap = 512 * 1024
    private static let imageByteCap = 2 * 1024 * 1024

    /// The number of `<link>` candidates worth trying before falling through. A page
    /// listing thirty icons is a page that will not produce a better one at number
    /// thirty-one.
    private static let maximumLinkCandidates = 6

    /// When none of those first candidates gave a usable icon (all missing, too small or
    /// fully transparent), the page's plain `rel="icon"` links past them are still worth
    /// this many more requests, largest first: a site can list a row of touch icons and
    /// declare its one real favicon last.
    private static let maximumFaviconFallbacks = 2

    private static let htmlAccept = "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"
    private static let imageAccept = "image/avif,image/webp,image/apng,image/*,*/*;q=0.8"

    private let session: URLSession
    private let judge: LogoJudge
    private let canRequest: @Sendable () async -> Bool

    init(
        configuration: URLSessionConfiguration = .ephemeral,
        judge: LogoJudge = .platform,
        userAgent: String = LogoJudge.userAgent,
        canRequest: @escaping @Sendable () async -> Bool = { true }
    ) {
        self.canRequest = canRequest
        self.judge = judge
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 20
        // Nothing is stored between requests: no cookies going out, none kept, no cache
        // on disk. A logo fetch should leave no trace in the container but the PNG.
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        // A default `URLSession` user agent gets a 403 from a good half of the sites in
        // a real subscription list. This is not a disguise — the request is exactly what
        // it appears to be, a fetch of one public icon — it is the string those sites
        // are willing to answer.
        configuration.httpAdditionalHeaders = [
            "User-Agent": userAgent,
            "Accept-Language": "en;q=0.9"
        ]
        session = URLSession(configuration: configuration)
    }

    // MARK: - Fetching

    /// The best logo found for `domain`, as PNG-or-whatever bytes for `LogoStore` to
    /// re-encode, or `nil` when the domain has nothing usable to offer; and the site's
    /// own dark-mode version of it when its home page declares one
    /// (`<link rel="icon" media="(prefers-color-scheme: dark)">`). The dark one costs no
    /// extra page request: it comes from the same home page, and only its own file is
    /// downloaded. Nothing else guesses at a dark version.
    ///
    /// Never throws: a fetch that fails is a subscription that keeps its letter, which
    /// is a perfectly good outcome and not worth an error path at every call site.
    func fetchWithDarkVariant(domain: String, allowGoogleFallback: Bool) async -> (logo: Data?, dark: Data?) {
        guard let host = Subscription.normalizedDomain(domain) else { return (nil, nil) }

        let page = await iconLinkCandidates(forHost: host)
        guard var logo = await bestLogo(host: host, pageLinks: page.regular, allowGoogleFallback: allowGoogleFallback) else {
            return (nil, nil)
        }
        var dark = await bestDarkImage(page.dark)
        if let split = AdaptiveSVG.split(logo) {
            logo = split.light
            if dark == nil { dark = split.dark }
        }
        return (logo, dark)
    }

    /// Only the site's own dark-mode icon, for a logo already on disk: one home-page
    /// request, then that icon's file. `nil` when the site declares none, which is most.
    func fetchDarkVersion(domain: String) async -> Data? {
        guard let host = Subscription.normalizedDomain(domain) else { return nil }
        return await bestDarkImage(await iconLinkCandidates(forHost: host).dark)
    }

    private func bestDarkImage(_ links: [URL]) async -> Data? {
        var fallback: Data?
        for url in links.prefix(Self.maximumLinkCandidates) {
            guard !Task.isCancelled else { return nil }
            guard let data = await iconData(from: url), let side = judge.side(data) else { continue }
            guard side >= LogoRules.minimumDimension, !judge.isBlank(data) else { continue }

            if side >= Self.fullSize, judge.isClearMark(data, true) { return data }
            if fallback == nil { fallback = data }
        }
        return fallback
    }

    /// The order: the page's first `maximumLinkCandidates` links, largest first; when none
    /// of them was usable, up to `maximumFaviconFallbacks` of the page's later
    /// `rel="icon"` links; then the well-known paths; then, in the direct edition and when
    /// allowed, Google's copy. A candidate that is too small or fully transparent is
    /// never kept. A well-known path is a guess: some servers answer it with a default
    /// icon that is not the site's own, so below full size it never takes the place of an
    /// icon the page itself declared.
    private func bestLogo(host: String, pageLinks: [LogoCandidates.IconLink], allowGoogleFallback: Bool) async -> Data? {
        var best: (data: Data, side: Int, isClearMark: Bool, isDeclared: Bool)?
        var tried = Set<URL>()

        /// `declared`: the page's own link named this file, rather than a guessed path.
        func consider(_ candidate: Data, declared: Bool = false) -> Bool {
            guard let side = judge.side(candidate), side >= LogoRules.minimumDimension,
                  !judge.isBlank(candidate)
            else { return false }
            // A guess that is merely larger than the declared favicon is not better
            // evidence of the site's logo; a full-size touch icon is.
            if !declared, let current = best, current.isDeclared, side < Self.fullSize { return false }

            let isClearMark = side >= Self.fullSize && judge.isClearMark(candidate, false)
            let outranksCurrent = best.map { current in
                isClearMark == current.isClearMark ? side > current.side : isClearMark
            } ?? true
            if outranksCurrent {
                best = (candidate, side, isClearMark, declared)
            }
            return isClearMark && side >= Self.goodEnough
        }

        for url in pageLinks.prefix(Self.maximumLinkCandidates).map(\.url) {
            guard !Task.isCancelled else { return best?.data }
            guard tried.insert(url).inserted, let data = await iconData(from: url) else { continue }
            if consider(data, declared: true) { return best?.data }
        }

        // Every larger icon was missing, tiny or blank: the site's declared favicon may
        // sit past the limit, behind a row of touch icons.
        if best == nil {
            let fallbacks = LogoCandidates.faviconFallbacks(
                pageLinks, after: Self.maximumLinkCandidates, atMost: Self.maximumFaviconFallbacks
            )
            for url in fallbacks {
                guard !Task.isCancelled else { return best?.data }
                guard tried.insert(url).inserted, let data = await iconData(from: url) else { continue }
                if consider(data, declared: true) { return best?.data }
            }
        }

        // Once we have a large site icon, only the conventional browser favicon is
        // still worth trying. Probing more touch icons would add requests for tiles.
        let knownURLs = LogoCandidates.urls(forDomain: host)
        let remaining = (best?.side ?? 0) >= Self.goodEnough
            ? knownURLs.filter { $0.lastPathComponent == "favicon.ico" }
            : knownURLs
        for url in remaining {
            guard !Task.isCancelled else { return best?.data }
            guard tried.insert(url).inserted, let data = await iconData(from: url) else { continue }
            if consider(data) { return best?.data }
        }

        #if OBOLO_DIRECT
        // Google's 128-pixel copy can improve on a missing or small site icon.
        if allowGoogleFallback,
           (best?.side ?? 0) < 64,
           let url = URL(string: "https://www.google.com/s2/favicons?domain=\(host)&sz=128"),
           let data = await iconData(from: url) {
            // Google's copy is asked for by the user's choice, not guessed: it ranks as before.
            _ = consider(data, declared: true)
        }
        #endif

        return best?.data
    }

    /// The icons the site's own home page declares, largest first: the regular links (kept
    /// whole, so the favicon fallback can tell a `rel="icon"` from a touch icon), and the
    /// URLs of those declared for dark mode only.
    private func iconLinkCandidates(forHost host: String) async -> (regular: [LogoCandidates.IconLink], dark: [URL]) {
        guard let root = URL(string: "https://\(host)/") else { return ([], []) }
        var fetched = await get(root, byteCap: Self.htmlByteCap, accept: Self.htmlAccept)
        // Bare domains that redirect through `http://www.<host>/` are blocked by ATS; retry `https://www.<host>/`.
        if fetched == nil, !host.hasPrefix("www."), let www = URL(string: "https://www.\(host)/") {
            fetched = await get(www, byteCap: Self.htmlByteCap, accept: Self.htmlAccept)
        }
        guard let (data, response) = fetched else { return ([], []) }

        // Resolved against wherever the redirects landed, not against what was asked
        // for: a bare domain often ends up on `www.example.com/nl`, and a relative href
        // means something different from each.
        let base = response.url ?? root
        let html = String(decoding: data, as: UTF8.self)
        return (
            LogoCandidates.iconLinks(inHTML: html, baseURL: base),
            LogoCandidates.darkIconLinks(inHTML: html, baseURL: base).map(\.url)
        )
    }

    /// Bytes from a candidate URL. The ranking pass decodes them before considering them.
    private func iconData(from url: URL) async -> Data? {
        guard let (data, response) = await get(url, byteCap: Self.imageByteCap, accept: Self.imageAccept) else { return nil }
        let contentType = (response.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        if contentType.contains("text/html") { return nil }
        return data
    }

    /// A GET that stops reading at `byteCap` and treats anything but a 2xx as nothing.
    ///
    /// Streamed rather than fetched whole so the cap is real: `data(for:)` would have
    /// downloaded the whole of a 30 MB page before this could decline it.
    private func get(_ url: URL, byteCap: Int, accept: String) async -> (Data, HTTPURLResponse)? {
        // One lookup can make several requests, including retries and the Google fallback.
        guard await canRequest(), !Task.isCancelled else { return nil }
        var request = URLRequest(url: url)
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.httpShouldHandleCookies = false

        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return nil
            }
            var data = Data()
            data.reserveCapacity(min(byteCap, 64 * 1024))
            for try await byte in bytes {
                data.append(byte)
                if data.count >= byteCap { break }
            }
            guard !data.isEmpty else { return nil }
            return (data, http)
        } catch {
            // Refused, timed out, no such host, cancelled: all the same answer here.
            return nil
        }
    }
}
