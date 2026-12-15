import Foundation
import os
import Testing

@Suite("Website logo requests", .serialized)
struct WebsiteLogoRequestTests {
    @Test("Direct defaults to public catalog logos only and Store ignores Direct preferences")
    @MainActor func importLogoPermissions() throws {
        let suite = "OboloLogoTests-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(managesLoginItem: false, defaults: defaults)
        #expect(!settings.fetchImportLogos)
        #if OBOLO_DIRECT
        #expect(settings.prefetchServiceLogos)
        settings.prefetchServiceLogos = false
        settings.fetchImportLogos = true
        let reopened = SettingsStore(managesLoginItem: false, defaults: defaults)
        #expect(!reopened.prefetchServiceLogos)
        #expect(reopened.fetchImportLogos)
        #else
        #expect(!settings.prefetchServiceLogos)
        defaults.set(true, forKey: "prefetchServiceLogos")
        defaults.set(true, forKey: "fetchImportLogos")
        let reopened = SettingsStore(managesLoginItem: false, defaults: defaults)
        #expect(!reopened.prefetchServiceLogos)
        #expect(!reopened.fetchImportLogos)
        #endif
    }

    @Test("Revoking permission after the page stops icon requests and fallbacks")
    func stopAfterPage() async {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LogoSiteFixture.self]
        let permission = OSAllocatedUnfairLock(initialState: true)
        let fetcher = LogoFetcher(configuration: configuration, canRequest: {
            permission.withLock { allowed in
                defer { allowed = false }
                return allowed
            }
        })
        _ = await fetcher.fetchWithDarkVariant(domain: "service.example", allowGoogleFallback: true)
        #expect(LogoSiteFixture.takeRequests().compactMap { $0.url?.absoluteString } == ["https://service.example/"])
    }

    @Test("A logo lookup follows the site's icon link and respects the distribution's fallback")
    func requestDestinations() async {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LogoSiteFixture.self]
        let fetcher = LogoFetcher(configuration: configuration)
        let source = "https://service.example/account?email=alice@elsewhere.example"
        let websiteURLs = [
            "https://service.example/",
            "https://assets.example/icon.png?revision=2",
            "https://service.example/apple-touch-icon.png",
            "https://service.example/apple-touch-icon-precomposed.png",
            "https://service.example/favicon.ico"
        ]

        // An imported backup may enable the direct edition's preference on a Store Mac.
        for enabled in [true, false] {
            _ = await fetcher.fetchWithDarkVariant(domain: source, allowGoogleFallback: enabled)
            var expected = websiteURLs
            #if OBOLO_DIRECT
            if enabled {
                expected.append("https://www.google.com/s2/favicons?domain=service.example&sz=128")
            }
            #endif
            let requests = LogoSiteFixture.takeRequests()
            #expect(requests.compactMap { $0.url?.absoluteString } == expected)
            #expect(requests.allSatisfy { $0.httpMethod == "GET" && $0.httpBody == nil })
            #expect(requests.allSatisfy { $0.value(forHTTPHeaderField: "Cookie") == nil })
        }

        _ = await fetcher.fetchDarkVersion(domain: source)
        #expect(LogoSiteFixture.takeRequests().compactMap { $0.url?.absoluteString } == [
            "https://service.example/",
            "https://assets.example/dark.png"
        ])
    }
}

/// Serve only the home page. The missing icons exercise every fallback without opening a connection.
private final class LogoSiteFixture: URLProtocol, @unchecked Sendable {
    private static let requests = OSAllocatedUnfairLock(initialState: [URLRequest]())

    static func takeRequests() -> [URLRequest] {
        requests.withLock { requests in
            defer { requests.removeAll() }
            return requests
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requests.withLock { $0.append(request) }
        let url = request.url!
        let isHomePage = url.absoluteString == "https://service.example/"
        let response = HTTPURLResponse(
            url: url, statusCode: isHomePage ? 200 : 404,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "text/html", "Set-Cookie": "fixture=1; Path=/"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if isHomePage {
            let html = """
                <link rel="icon" href="https://assets.example/icon.png?revision=2">
                <link rel="icon" media="(prefers-color-scheme: dark)" href="//assets.example/dark.png">
                """
            client?.urlProtocol(self, didLoad: Data(html.utf8))
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
