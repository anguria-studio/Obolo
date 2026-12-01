import Foundation
import AppAuth
import AppAuthCore
import Testing

// Every request made by these tests is answered in-process, including profile and message lookups.
private final class FixtureGmail: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let token = query.first { $0.name == "pageToken" }?.value
        var status = 200
        let fixture: String
        switch (url.lastPathComponent, token) {
        case ("profile", _): fixture = #"{"emailAddress":"tester@example.test"}"#
        case ("messages", nil): fixture = #"{"messages":[{"id":"gone"}],"nextPageToken":"next"}"#
        case ("messages", "next"): fixture = #"{"messages":[{"id":"gone"},{"id":"gone2"}]}"#
        case ("sample", _):
            let plain = Data("Your monthly subscription renews tomorrow.".utf8).base64EncodedString()
            fixture = """
            {"internalDate":"1700000000000","payload":{"mimeType":"multipart/alternative","headers":[{"name":"SUbJect","value":"Renewal"}],"parts":[
              {"mimeType":"text/html","body":{"data":"c2tpcA"}},
              {"mimeType":"text/plain","body":{"data":"\(plain)"}}]}}
            """
        case ("html", _):
            let html = "<head><style>.tracking{}</style></head><p>Monthly &amp; annual</p><img src='https://invalid.test/pixel'>"
            fixture = """
            {"internalDate":"1700000000000","payload":{"mimeType":"text/html","body":{"data":"\(Data(html.utf8).base64EncodedString())"}}}
            """
        case ("forbidden", _): status = 403; fixture = "{}"
        default: status = 404; fixture = "{}"
        }
        if request.value(forHTTPHeaderField: "Authorization") != "Bearer fixture" { status = 401 }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status,
            httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(fixture.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

struct GmailTests {
    private func reader() -> GmailReader {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FixtureGmail.self]
        return GmailReader(session: URLSession(configuration: configuration)) { "fixture" }
    }

    @Test @MainActor func desktopFlowUsesFreshPKCEAndLoopbackWithOnlyReadScope() throws {
        let installed = #"{"installed":{"client_id":"test.apps.googleusercontent.com","client_secret":"fixture"}}"#
        let client = try GoogleDesktopClient.decode(Data(installed.utf8))
        #expect(throws: FinderError.self) { try GoogleDesktopClient.decode(Data("{}".utf8)) }
        let handler = OIDRedirectHTTPHandler(successURL: nil)
        defer { handler.cancelHTTPListener() }
        var error: NSError?
        let redirect = handler.startHTTPListener(&error)
        #expect(error == nil)
        #expect(redirect.scheme == "http" && ["127.0.0.1", "[::1]", "::1"].contains(redirect.host ?? ""))
        #expect((redirect.port ?? 0) > 0)
        let request = GmailAuthorization.request(client: client, redirect: redirect)
        #expect(request.scope == "https://www.googleapis.com/auth/gmail.readonly")
        #expect(request.codeChallengeMethod == "S256")
        #expect((request.codeVerifier?.count ?? 0) >= 43)
        #expect(request.redirectURL == redirect)
        #expect(request.state != nil && request.state != GmailAuthorization.request(client: client, redirect: redirect).state)
    }

    @Test func profileAndNestedMessagesUseAuthorizedReadRequests() async throws {
        let reader = reader()
        #expect(try await reader.account() == "tester@example.test")
        let (message, date) = try await reader.message("sample")
        #expect(message.subject == "Renewal")
        #expect(message.body == "Your monthly subscription renews tomorrow.")
        #expect(date.timeIntervalSince1970 == 1_700_000_000)
        let (html, _) = try await reader.message("html")
        #expect(html.body.contains("Monthly & annual"))
        #expect(!html.body.contains("tracking") && !html.body.contains("invalid.test"))
        do {
            _ = try await reader.message("forbidden")
            Issue.record("Expected an authorization failure")
        } catch let error as GmailAPIError { #expect(error.status == 403) }
    }

    @Test @MainActor func gmailScanFollowsPageTokensDeduplicatesAndSurvivesRemovedMessages() async throws {
        let finder = MailFinder()
        let window = MailScanWindow(now: Date(), calendar: Calendar(identifier: .gregorian))
        let query = GmailReader.query(in: try #require(window.months.last))
        #expect(query.contains("after:\(Int(window.start.timeIntervalSince1970) - 1)"))
        #expect(query.contains("subject:abbonamento"))
        #expect(!query.contains("in:inbox"))
        try await finder.scanGmail(reader(), window: window)
        #expect(finder.total == 2 && finder.checked == 2 && finder.skipped == 2)
        #expect(finder.suggestions.isEmpty)
    }
}
