import Foundation
import AppAuth
import AppAuthCore
import OboloCore
import Testing

private final class GmailFixtureRequests: @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [String: Int] = [:]
    private var released = Set<String>()

    func record(_ id: String) -> Int {
        lock.withLock {
            counts[id, default: 0] += 1
            return counts[id, default: 0]
        }
    }

    func count(_ id: String) -> Int { lock.withLock { counts[id, default: 0] } }
    func reset(_ id: String) {
        lock.withLock {
            counts[id] = 0
            _ = released.remove(id)
        }
    }
    func release(_ id: String) { lock.withLock { _ = released.insert(id) } }
    func isReleased(_ id: String) -> Bool { lock.withLock { released.contains(id) } }
}

private actor GmailFixtureTrace {
    private(set) var refreshes: [Bool] = []
    private(set) var delays: [Int] = []

    func token(forceRefresh: Bool) -> String {
        refreshes.append(forceRefresh)
        return forceRefresh ? "fixture-refreshed" : "fixture"
    }

    func wait(seconds: Int) { delays.append(seconds) }
}

// Every request made by these tests is answered in-process, including profile and message lookups.
private final class FixtureGmail: URLProtocol, @unchecked Sendable {
    static let requests = GmailFixtureRequests()
    static let userQuota = #"{"error":{"code":403,"message":"Too many requests","errors":[{"domain":"usageLimits","reason":"userRateLimitExceeded"}]}}"#
    static let apiQuota = #"{"error":{"code":429,"status":"RESOURCE_EXHAUSTED","details":[{"@type":"type.googleapis.com/google.rpc.ErrorInfo","domain":"googleapis.com","reason":"RATE_LIMIT_EXCEEDED"}]}}"#
    static let scopeDenied = #"{"error":{"code":403,"status":"PERMISSION_DENIED","details":[{"@type":"type.googleapis.com/google.rpc.ErrorInfo","reason":"ACCESS_TOKEN_SCOPE_INSUFFICIENT","domain":"googleapis.com"}]}}"#
    static let dailyQuota = #"{"error":{"code":403,"errors":[{"domain":"usageLimits","reason":"dailyLimitExceeded"}]}}"#
    private static let recoveredMessage = #"{"internalDate":"1700000000000","payload":{"mimeType":"text/plain","headers":[{"name":"Subject","value":"Recovered"}]}}"#

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let token = query.first { $0.name == "pageToken" }?.value
        let search = query.first { $0.name == "q" }?.value ?? ""
        let id = url.lastPathComponent
        let attempt = Self.requests.record(id)
        let authorization = request.value(forHTTPHeaderField: "Authorization")
        let isResumeFixture = authorization == "Bearer fixture-resume"
        var status = 200
        var headers: [String: String]?
        let fixture: String
        switch (id, token) {
        case ("quotaSequence", _) where attempt == 1:
            status = 403
            headers = ["Retry-After": "2"]
            fixture = Self.userQuota
        case ("quotaSequence", _) where attempt == 2:
            status = 429
            headers = ["Retry-After": "4"]
            fixture = Self.apiQuota
        case ("quotaSequence", _): fixture = Self.recoveredMessage
        case ("staleGmailToken", _) where authorization == "Bearer fixture-refreshed":
            fixture = Self.recoveredMessage
        case ("staleGmailToken", _), ("rejectedGmailToken", _):
            status = 401
            fixture = #"{"error":{"code":401,"errors":[{"reason":"authError"}]}}"#
        case ("scopeDenied", _): status = 403; fixture = Self.scopeDenied
        case ("dailyQuota", _): status = 403; fixture = Self.dailyQuota
        case ("messages", nil) where isResumeFixture && search.contains("from:googleplay-noreply@google.com"):
            fixture = #"{"messages":[{"id":"resumeFirst"},{"id":"resumeSecond"}]}"#
        case ("messages", _) where isResumeFixture:
            fixture = #"{"messages":[]}"#
        case ("resumeSecond", _) where !Self.requests.isReleased(id):
            status = 403
            fixture = Self.userQuota
        case ("resumeFirst", _), ("resumeSecond", _):
            fixture = #"{"internalDate":"1784462400000","payload":{"mimeType":"text/plain","headers":[{"name":"From","value":"Google Play <googleplay-noreply@google.com>"},{"name":"Subject","value":"Receipt"}]}}"#

        case ("profile", _): fixture = #"{"emailAddress":"tester@example.test"}"#
        case ("messages", nil) where search.contains("from:googleplay-noreply@google.com"):
            fixture = #"{"messages":[{"id":"playcancel"},{"id":"playpaid"},{"id":"playreminder"}]}"#
        case ("playcancel", _), ("playpaid", _), ("playreminder", _):
            let subject: String
            let body: String
            let timestamp: String
            switch url.lastPathComponent {
            case "playcancel":
                subject = "Your Google Play subscription has been canceled"
                body = "Your subscription to Google One 100 GB has been canceled.\nYou can continue to access your subscription until July 19, 2027.\nOrder number: SOP.1111-2222-3333-44444"
                timestamp = "1784656800000"
            case "playpaid":
                subject = "Your Google Play order receipt"
                body = "Your subscription from Google LLC on Google Play has renewed.\nOrder number: SOP.1111-2222-3333-44444..3\nOrder date: July 19, 2026\nItem\nGoogle One 100 GB\nAuto-renewing subscription\nTotal: €19.99\nPayment method: Revolut"
                timestamp = "1784462400000"
            default:
                subject = "Your subscription will renew soon"
                body = """
                <p>Your subscription to Google One 100 GB will renew on July 19, 2026.</p>
                <p>Subscription: Google One 100 GB</p><p>Price: €19.99/year</p>
                <p>Next payment date: July 19, 2026</p>
                <a href="https://play.google.com/store/account/subscriptions?sku=100gb.annual&amp;package=com.example.storage">Manage subscription</a>
                """
                timestamp = "1781870400000"
            }
            let mimeType = url.lastPathComponent == "playreminder" ? "text/html" : "text/plain"
            fixture = """
            {"internalDate":"\(timestamp)","payload":{"mimeType":"\(mimeType)","headers":[{"name":"From","value":"Google Play <googleplay-noreply@google.com>"},{"name":"Subject","value":"\(subject)"}],"body":{"data":"\(Data(body.utf8).base64EncodedString())"}}}
            """
        case ("messages", nil) where search.contains("from:paypal.com"):
            fixture = #"{"messages":[{"id":"annual1"},{"id":"annual2"}]}"#
        case ("messages", nil) where search.contains("from:basic-fit"):
            fixture = #"{"messages":[{"id":"club"}]}"#
        case ("annual1", _), ("annual2", _):
            let ms = url.lastPathComponent == "annual1" ? "1740571200000" : "1772107200000"
            fixture = """
            {"internalDate":"\(ms)","snippet":"You sent a payment of €18.29 to Example Hosting.","payload":{"mimeType":"text/plain","headers":[{"name":"From","value":"service@paypal.it"},{"name":"Subject","value":"Your payment"}]}}
            """
        case ("club", _):
            let text = Data("Your Basic-Fit membership is confirmed.\nFirst 4-week period: €9.99".utf8).base64EncodedString()
            fixture = """
            {"internalDate":"1692100800000","payload":{"mimeType":"text/plain","headers":[{"name":"From","value":"Basic-Fit <membership@basic-fit.com>"},{"name":"Subject","value":"Welcome to Basic-Fit!"}],"body":{"data":"\(text)"}}}
            """
        case ("messages", nil): fixture = #"{"messages":[{"id":"gone"}],"nextPageToken":"next"}"#
        case ("messages", "next"): fixture = #"{"messages":[{"id":"gone"},{"id":"gone2"}]}"#
        case ("sample", _):
            let plain = Data("Your monthly subscription renews tomorrow.".utf8).base64EncodedString()
            fixture = """
            {"internalDate":"1700000000000","payload":{"mimeType":"multipart/alternative","headers":[{"name":"SUbJect","value":"Renewal"}],"parts":[
              {"mimeType":"text/html","body":{"data":"c2tpcA"}},
              {"mimeType":"text/plain","body":{"data":"\(plain)"}}]}}
            """
        case ("pdfmessage", _):
            fixture = """
            {"internalDate":"1700000000000","payload":{"mimeType":"multipart/mixed","parts":[
              {"mimeType":"application/pdf","filename":"invoice-0042.pdf","body":{"attachmentId":"pdfattachment","size":3000}},
              {"mimeType":"application/pdf","filename":"photo.pdf","body":{"attachmentId":"unrelated","size":3000}}]}}
            """
        case ("pdfattachment", _):
            let pdf = try! MailPreviewTests.sampleInvoicePDF()
            let encoded = pdf.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            fixture = "{\"data\":\"\(encoded)\"}"
        case ("multipartreceipt", _):
            let receipt = """
            Receipt from Example Studio €12.00 Paid November 4, 2026
            Nov 4–Dec 4, 2026
            Fieldnotes subscription Qty 1 €10.00
            Subtotal €10.00
            VAT (20%) €2.00
            Total €12.00
            Amount paid €12.00
            """
            let plain = Data(receipt.utf8).base64EncodedString()
            let html = Data(("<p>" + receipt.replacingOccurrences(of: "\n", with: "</p><p>") + "</p>").utf8).base64EncodedString()
            let pdf = try! MailPreviewTests.sampleInvoicePDF("VAT")
            fixture = """
            {"internalDate":"1793793600000","payload":{"mimeType":"multipart/mixed","parts":[
              {"mimeType":"multipart/alternative","parts":[
                {"mimeType":"text/plain","body":{"data":"\(plain)"}},
                {"mimeType":"text/html","body":{"data":"\(html)"}}]},
              {"mimeType":"application/pdf","filename":"invoice.pdf","body":{"data":"\(pdf.base64EncodedString())"}}]}}
            """
        case ("alternative", _):
            let plain = Data("Read your purchase details online.".utf8).base64EncodedString()
            let html = Data("<p>Claude Pro</p><p>Amount paid $20.00</p>".utf8).base64EncodedString()
            fixture = """
            {"internalDate":"1700000000000","payload":{"mimeType":"multipart/alternative","parts":[
              {"mimeType":"text/plain","body":{"data":"\(plain)"}},
              {"mimeType":"text/html","body":{"data":"\(html)"}}]}}
            """
        case ("html", _):
            let html = "<head><style>.tracking{}</style></head><p>Monthly &amp; annual</p><img src='https://invalid.test/pixel'>"
            fixture = """
            {"internalDate":"1700000000000","payload":{"mimeType":"text/html","body":{"data":"\(Data(html.utf8).base64EncodedString())"}}}
            """
        case ("forbidden", _): status = 403; fixture = "{}"
        default: status = 404; fixture = "{}"
        }
        if !isResumeFixture && authorization != "Bearer fixture" && authorization != "Bearer fixture-refreshed" { status = 401 }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status,
            httpVersion: nil, headerFields: headers)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(fixture.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

struct GmailTests {
    @Test func sourceLinksIdentifyTheAccountAndMessage() throws {
        let account = "o'brien+test@example.org"
        let gmail = try #require(MailSourceLink.gmail(messageID: "18f0123abc", account: account))
        let url = try #require(URLComponents(url: gmail, resolvingAgainstBaseURL: false))
        #expect(url.host == "mail.google.com")
        #expect(url.queryItems == [URLQueryItem(name: "authuser", value: account)])
        #expect(url.fragment == "all/18f0123abc")
        #expect(MailSourceLink.gmail(messageID: "18f0123abc", account: nil) == nil)

        let mail = try #require(MailSourceLink.appleMail(messageID: "<one/two@sender.test>", discoveredID: "one/two@sender.test"))
        #expect(mail.absoluteString.removingPercentEncoding == "message://<one/two@sender.test>")
        #expect(MailSourceLink.appleMail(messageID: "123", discoveredID: "") == nil)
    }

    private func reader(token: @escaping @Sendable (Bool) async throws -> String = { _ in "fixture" }) -> GmailReader {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FixtureGmail.self]
        return GmailReader(session: URLSession(configuration: configuration), token: token)
    }

    @Test func gmailDistinguishesQuotaFromInsufficientOAuthScope() {
        let userLimit = GmailAPIError(status: 403, data: Data(FixtureGmail.userQuota.utf8))
        #expect(userLimit.isRateLimited && userLimit.canRetryLater && !userLimit.needsReconnect)
        #expect(userLimit.diagnosticReason == "userRateLimitExceeded")

        let apiLimit = GmailAPIError(status: 429, data: Data(FixtureGmail.apiQuota.utf8))
        #expect(apiLimit.isRateLimited && apiLimit.canRetryLater && !apiLimit.needsReconnect)
        #expect(apiLimit.diagnosticReason == "rateLimitExceeded")

        let denied = GmailAPIError(status: 403, data: Data(FixtureGmail.scopeDenied.utf8))
        #expect(!denied.isRateLimited && !denied.canRetryLater && denied.needsReconnect)
        #expect(denied.diagnosticReason == "insufficientPermissions")

        let daily = GmailAPIError(status: 403, data: Data(FixtureGmail.dailyQuota.utf8))
        #expect(!daily.isRateLimited && daily.canRetryLater && !daily.needsReconnect)
        #expect(daily.diagnosticReason == "dailyLimitExceeded")
    }

    @Test func gmailRetriesUserQuotaAndHTTP429BeforeSucceeding() async throws {
        let id = "quotaSequence"
        FixtureGmail.requests.reset(id)
        let trace = GmailFixtureTrace()
        var gmail = reader { await trace.token(forceRefresh: $0) }
        gmail.sleepForRetry = { await trace.wait(seconds: $0) }
        let (message, _) = try await gmail.message(id)
        #expect(message.subject == "Recovered")
        #expect(FixtureGmail.requests.count(id) == 3)
        #expect(await trace.delays == [2, 4])
        #expect(await trace.refreshes.allSatisfy { !$0 })
    }

    @Test(arguments: ["scopeDenied", "dailyQuota"]) func gmailDoesNotAutomaticallyRetryTerminalHTTP403(id: String) async throws {
        FixtureGmail.requests.reset(id)
        let trace = GmailFixtureTrace()
        var gmail = reader { await trace.token(forceRefresh: $0) }
        gmail.sleepForRetry = { await trace.wait(seconds: $0) }
        do {
            _ = try await gmail.message(id)
            Issue.record("Expected a terminal Gmail 403")
        } catch let error as GmailAPIError {
            #expect(error.status == 403)
            #expect(error.needsReconnect == (id == "scopeDenied"))
            #expect(error.canRetryLater == (id == "dailyQuota"))
        }
        #expect(FixtureGmail.requests.count(id) == 1)
        #expect(await trace.delays.isEmpty)
        #expect(await trace.refreshes == [false])
    }

    @Test func gmailForcesTokenRefreshOnlyOnceOnHTTP401() async throws {
        let trace = GmailFixtureTrace()
        var gmail = reader { await trace.token(forceRefresh: $0) }
        gmail.sleepForRetry = { await trace.wait(seconds: $0) }
        let (message, _) = try await gmail.message("staleGmailToken")
        #expect(message.subject == "Recovered")
        #expect(await trace.refreshes == [false, true])

        let rejectedTrace = GmailFixtureTrace()
        let rejected = reader { await rejectedTrace.token(forceRefresh: $0) }
        do {
            _ = try await rejected.message("rejectedGmailToken")
            Issue.record("Expected Gmail to reject both token attempts")
        } catch let error as GmailAPIError {
            #expect(error.status == 401 && error.needsReconnect)
        }
        #expect(await rejectedTrace.refreshes == [false, true])
        #expect(await trace.delays.isEmpty)
    }

    @Test @MainActor func gmailResumeStartsWithTheFirstUnfinishedMessage() async throws {
        let first = "resumeFirst"
        let second = "resumeSecond"
        FixtureGmail.requests.reset(first)
        FixtureGmail.requests.reset(second)
        let finder = MailFinder()
        let window = MailScanWindow(now: Date(timeIntervalSince1970: 1_796_126_400), calendar: Calendar(identifier: .gregorian))
        var gmail = reader { _ in "fixture-resume" }
        gmail.sleepForRetry = { _ in }
        do {
            try await finder.scanGmail(gmail, window: window)
            Issue.record("Expected a transient Gmail quota failure")
        } catch let error as GmailAPIError {
            #expect(error.isRateLimited && !error.needsReconnect)
        }
        #expect(finder.total == 2 && finder.checked == 1 && finder.skipped == 0)
        #expect(FixtureGmail.requests.count(first) == 1)
        let quotaAttempts = FixtureGmail.requests.count(second)
        #expect(quotaAttempts > 1)

        FixtureGmail.requests.release(second)
        try await finder.scanGmail(gmail, window: window, resuming: true)
        #expect(finder.total == 2 && finder.checked == 2 && finder.skipped == 0)
        #expect(FixtureGmail.requests.count(first) == 1)
        #expect(FixtureGmail.requests.count(second) == quotaAttempts + 1)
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

    @Test func discoveryIncludesBodyPhrasesAndGroundsSplitReceipts() {
        let now = Date()
        let query = GmailReader.query(in: DateInterval(start: now.addingTimeInterval(-3600), end: now))
        #expect(query.contains("subject:ricevuta") && query.contains("\"amount paid\""))
        #expect(query.contains("\"Claude Pro\"") && query.contains("\"ChatGPT Plus\""))
        #expect(query.contains("filename:invoice"))
        let data = ["Claude Pro", "Amount paid $20.00"]
        #expect(MailAnalysis.evidence(in: data, name: "Claude Pro", line: 1, supportingLine: 2) == data.joined(separator: " … "))
        #expect(MailAnalysis.evidence(in: ["OpenAI API credits", data[1]], name: "OpenAI", line: 1, supportingLine: 2) == nil)
        #expect(MailAnalysis.evidence(in: ["Upgrade to Claude Pro", data[1]], name: "Claude Pro", line: 1, supportingLine: 2) == nil)
        #expect(MailAnalysis.evidence(in: ["Puoi risparmiare fino a €200 sul rinnovo"], name: "Rewards", line: 1, supportingLine: nil) == nil)
        func plans(_ body: String, subject: String = "Order confirmation") -> [String] {
            MailAnalysis.settledPlans(in: body, subject: subject, date: now).map(\.name)
        }
        #expect(plans("Claude Pro\nAmount paid\n€20.00") == ["Claude Pro"])
        #expect(plans("Claude Pro\nAmount paid $0.00\nPrice $20.00").isEmpty)
        #expect(plans("ChatGPT Plus\nAmount paid $20.00", subject: "Payment failed").isEmpty)
        #expect(plans("API credits\nAmount paid $20.00\nUpgrade to\nClaude Pro").isEmpty)
        let long = String(repeating: "Ordinary receipt details. ", count: 500) + "Your Fieldnotes subscription renews tomorrow."
        #expect(MailAnalysis.evidenceLines(in: long).contains { $0.contains("subscription renews") })
    }

    @Test func profileAndNestedMessagesUseAuthorizedReadRequests() async throws {
        let reader = reader()
        #expect(try await reader.account() == "tester@example.test")
        let (message, date) = try await reader.message("sample")
        #expect(message.subject == "Renewal")
        #expect(message.body == "Your monthly subscription renews tomorrow.")
        #expect(date.timeIntervalSince1970 == 1_700_000_000)
        let (alternative, _) = try await reader.message("alternative")
        #expect(alternative.body.contains("Claude Pro") && alternative.body.contains("Amount paid $20.00"))
        let (html, _) = try await reader.message("html")
        #expect(html.body.contains("Monthly & annual"))
        #expect(!html.body.contains("tracking") && !html.body.contains("invalid.test"))
        do {
            _ = try await reader.message("forbidden")
            Issue.record("Expected an authorization failure")
        } catch let error as GmailAPIError { #expect(error.status == 403) }
    }

    @Test func gmailReadsTheTextOfAnAttachedInvoice() async throws {
        let (message, _) = try await reader().message("pdfmessage")
        #expect(message.body.contains("Monthly renewal"))
    }

    @Test func receiptCopiesWithAPartialPDFKeepOneRecurringPrice() async throws {
        let (message, date) = try await reader().message("multipartreceipt")
        #expect(message.receiptSections?.count == 3)
        func finding(_ message: BillingMessage) async throws -> MailFinding {
            let items = try await MailAnalysis.findings(in: message, date: date, messageID: "receipt")
            #expect(items.count == 1)
            return try #require(items.first)
        }
        let regular = try await finding(message)
        #expect(regular.facts?.recurringPrice == 12 && regular.facts?.cycle == .monthly)
        #expect(MailProductHistory.group([regular]).first?.prefill.price == 12)

        var credited = message
        let original = try #require(message.receiptSections?.first)
        credited.receiptSections?.append(original + "\nCredit applied −€1.00")
        let adjusted = try await finding(credited)
        #expect(adjusted.facts?.isAdjusted == true && adjusted.facts?.recurringPrice == nil)
    }

    @Test @MainActor func gmailScanFollowsPageTokensDeduplicatesAndSurvivesRemovedMessages() async throws {
        let finder = MailFinder()
        let window = MailScanWindow(now: Date(timeIntervalSince1970: 1_796_126_400), calendar: Calendar(identifier: .gregorian))
        let query = GmailReader.query(in: try #require(window.months.last))
        #expect(query.contains("after:\(Int(window.start.timeIntervalSince1970) - 1)"))
        #expect(query.contains("subject:abbonamento"))
        #expect(!query.contains("in:inbox"))
        try await finder.scanGmail(reader(), window: window)
        #expect(finder.total == 8 && finder.checked == 8 && finder.skipped == 2)
        let google = try #require(finder.suggestions.first { $0.play != nil })
        #expect(google.play?.status == .cancelledWithAccess && google.findings.count == 3)
        #expect(google.prefill.status == .cancelled && google.prefill.endsOn == BillingDay(isoDate: "2027-07-19"))
        #expect(google.prefill.price == Decimal(string: "19.99"))
        #expect(google.prefill.cycle == .yearly)
        #expect(google.findings.contains { $0.playReceipt?.sku == "com.example.storage:100gb.annual" })
        #expect(google.prefill.paymentMethod == "Revolut" && google.prefill.nextRenewalDate == nil)
        let hosting = try #require(finder.suggestions.first { $0.name == "Example Hosting" })
        #expect(hosting.prefill.cycle == .yearly && hosting.prefill.price == Decimal(string: "18.29"))
        let membership = try #require(finder.suggestions.first { $0.name == "Basic-Fit" })
        #expect(membership.isHistoricalMembership && membership.prefill.cycle == .everyFourWeeks && membership.prefill.price == nil)
    }
}
