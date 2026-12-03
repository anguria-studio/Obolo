import Foundation
import AppAuth
import AppAuthCore
import OboloCore
import Testing

private final class GmailFixtureRequests: @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [String: Int] = [:]
    private var released = Set<String>()
    private var queries: [String: [URLQueryItem]] = [:]

    func record(_ id: String) -> Int {
        lock.withLock {
            counts[id, default: 0] += 1
            return counts[id, default: 0]
        }
    }

    func count(_ id: String) -> Int { lock.withLock { counts[id, default: 0] } }
    func record(_ id: String, query: [URLQueryItem]) { lock.withLock { queries[id] = query } }
    func query(_ id: String) -> [URLQueryItem] { lock.withLock { queries[id] ?? [] } }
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
        Self.requests.record(id, query: query)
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
        case ("messages", nil) where search.contains("subject:welcome"):
            fixture = #"{"messages":[{"id":"club"}]}"#
        case ("annual1", _), ("annual2", _):
            let ms = url.lastPathComponent == "annual1" ? "1740571200000" : "1772107200000"
            fixture = """
            {"internalDate":"\(ms)","snippet":"You sent a payment of €18.29 to Example Hosting.","payload":{"mimeType":"text/plain","headers":[{"name":"From","value":"service@paypal.it"},{"name":"Subject","value":"Your payment"}]}}
            """
        case ("club", _):
            let text = Data("Your Example Club membership is confirmed.\nFirst 4-week period: €9.99".utf8).base64EncodedString()
            fixture = """
            {"internalDate":"1692100800000","payload":{"mimeType":"text/plain","headers":[{"name":"From","value":"Example Club <membership@club.example.test>"},{"name":"Subject","value":"Welcome to Example Club!"}],"body":{"data":"\(text)"}}}
            """
        case ("headerOnly", _) where query.contains(URLQueryItem(name: "format", value: "metadata")):
            fixture = #"{"id":"headerOnly","internalDate":"1793793600000","snippet":"You paid €12.00 to Example Studio","payload":{"headers":[{"name":"from","value":"Example Studio <billing@example.com>"},{"name":"Subject","value":"Your receipt #4411"},{"name":"Date","value":"Tue, 3 Nov 2026 12:00:00 +0000"},{"name":"To","value":"Tester <tester@example.test>"}]}}"#
        case ("contractmessage", _):
            let pdf = try! MailPreviewTests.sampleInvoicePDF("Monthly fee by SEPA direct debit")
            fixture = """
            {"internalDate":"1700000000000","payload":{"mimeType":"multipart/mixed","headers":[{"name":"From","value":"Club Example <hello@club.example.com>"},{"name":"Subject","value":"Welcome to Club Example"}],"parts":[
              {"mimeType":"application/pdf","filename":"Lidmaatschapsovereenkomst.pdf","body":{"data":"\(pdf.base64EncodedString())"}},
              {"mimeType":"application/pdf","filename":"document.pdf","body":{"data":"\(try! MailPreviewTests.sampleInvoicePDF("Contract terms signed").base64EncodedString())"}}]}}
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
        case ("octetinvoice", _), ("octetjunk", _), ("declaredinvoice", _), ("octetunnamed", _):
            let (type, name, attachment): (String, String, String) = switch url.lastPathComponent {
            case "octetinvoice": ("application/octet-stream", "FATTURA_2026_61_AB01234567.pdf", "telcopdf")
            case "octetjunk": ("application/octet-stream", "FATTURA_2026_61_AB01234567.pdf", "notapdf")
            case "declaredinvoice": ("application/pdf", "Fattura-2026-61.PDF", "telcopdf")
            default: ("binary/octet-stream", "Documento_2026_61.pdf", "telcopdf")
            }
            let html = Data("<html><body><p>Gentile cliente, in allegato la fattura del mese.</p></body></html>".utf8)
                .base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            fixture = """
            {"internalDate":"1700000000000","payload":{"mimeType":"multipart/mixed","headers":[{"name":"Subject","value":"La tua fattura"},{"name":"From","value":"Telco <fatture@telco.example.test>"}],"parts":[
              {"mimeType":"text/html","filename":"","body":{"data":"\(html)"}},
              {"mimeType":"\(type)","filename":"\(name)","body":{"attachmentId":"\(attachment)","size":3000}}]}}
            """
        case ("telcopdf", _):
            let pdf = try! MailPreviewTests.sampleInvoicePDF("Totale da pagare 29,90 €")
            fixture = "{\"data\":\"\(pdf.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_"))\"}"
        case ("notapdf", _):
            // A zip archive's signature and some text, under a .pdf name.
            let bytes = Data([0x50, 0x4B, 0x03, 0x04]) + Data(repeating: 0x41, count: 2_000) + Data("Totale da pagare 99,00".utf8)
            fixture = "{\"data\":\"\(bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_"))\"}"
        case ("pdfattachment", _):
            let pdf = try! MailPreviewTests.sampleInvoicePDF()
            let encoded = pdf.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            fixture = "{\"data\":\"\(encoded)\"}"
        case ("playeea", _):
            fixture = #"""
{"internalDate": "1784455976000", "payload": {"mimeType": "multipart/mixed", "headers": [{"name": "From", "value": "Google Play <googleplay-noreply@google.com>"}, {"name": "Subject", "value": "Your Google Play Order Receipt from 19 Jul 2026"}], "parts": [{"mimeType": "multipart/alternative", "parts": [{"mimeType": "text/plain", "filename": "", "body": {"data": "R29vZ2xlIFBsYXkKClRoYW5rIHlvdQoKWW91ciBzdWJzY3JpcHRpb24gZnJvbSBHb29nbGUgQ29tbWVyY2UgTGltaXRlZCBvbiBHb29nbGUgUGxheSBjb250aW51ZXMgYW5kCnlvdSd2ZSBiZWVuIGNoYXJnZWQuIE1hbmFnZSB5b3VyIHN1YnNjcmlwdGlvbnMKClRvIGhlbHAga2VlcCB5b3VyIHN1YnNjcmlwdGlvbiBhY3RpdmUsIGFkZCBhIGJhY2t1cCBwYXltZW50IG1ldGhvZC4KCkFkZCBiYWNrdXAKCk9yZGVyIG51bWJlcjogU09QLjEyMzQtNTY3OC05MDEyLTM0NTY3Li4zCk9yZGVyIGRhdGU6IDE5IEp1bCAyMDI2IDEyOjEyOjU0IENFU1QKWW91ciBhY2NvdW50OiByZWFkZXJAZXhhbXBsZS5jb20KCkl0ZW0gUHJpY2UKCjEwMCBHQiAoQ2xvdWRib3gpIChieSBDbG91ZGJveCBMTEMpIDE5LDk5IOKCrAoKQXV0by1yZW5ld2luZyBzdWJzY3JpcHRpb24KClRvdGFsOiAxOSw5OSDigqwKCihJbmNsdWRlcyBWQVQgb2YgMyw2MCDigqwpCgpQYXltZW50IG1ldGhvZDoKClZpc2EtMTIzNAoKR29vZ2xlIENvbW1lcmNlIExpbWl0ZWQKR29yZG9uIEhvdXNlCkJhcnJvdyBTdHJlZXQKRHVibGluIDQKSXJlbGFuZAoKV2l0aGRyYXdhbCByaWdodHM6IFBsZWFzZSBmaW5kIGluZm9ybWF0aW9uIG9uIHRoZSByaWdodCBvZiB3aXRoZHJhd2FsIGluCnRoZSBhdHRhY2hlZCBUZXJtcyBvZiBTZXJ2aWNlLgoKUmVmdW5kczogSWYgeW91ciBwdXJjaGFzZSBkb2Vzbid0IHdvcmsgcHJvcGVybHkgb3IgZG9lc24ndCBtYXRjaCBpdHMKZGVzY3JpcHRpb24gb24gR29vZ2xlIFBsYXksIHlvdSBjYW4gcmVxdWVzdCBhIHJlZnVuZCBvbiB0aGUgR29vZ2xlIFBsYXkKd2Vic2l0ZS4KCkJ5IHN1YnNjcmliaW5nLCB5b3UgYXV0aG9yaXNlIHVzIHRvIGNoYXJnZSB5b3UgdGhlIHN1YnNjcmlwdGlvbiBjb3N0IChhcwpkZXNjcmliZWQgYWJvdmUpIGF1dG9tYXRpY2FsbHksIGNoYXJnZWQgdG8gdGhlIHBheW1lbnQgbWV0aG9kIHByb3ZpZGVkCnVudGlsIGNhbmNlbGxlZC4gTGVhcm4gaG93IHRvIGNhbmNlbC4gS2VlcCB0aGlzIGZvciB5b3VyIHJlY29yZHMuCgpWaWV3IHRoZSBHb29nbGUgUGxheSBSZWZ1bmQgUG9saWN5IGFuZCB0aGUgVGVybXMgb2YgU2VydmljZS4K"}}, {"mimeType": "text/html", "filename": "", "body": {"data": "PGh0bWwgbGFuZz1lbj48aGVhZD48dGl0bGU-Ckdvb2dsZSBQbGF5IHB1cmNoYXNlIDwvdGl0bGU-PC9oZWFkPgo8Ym9keSBkaXI9bHRyIGlkPWdhbW1hPgo8ZGl2IHN0eWxlPSJtYXgtd2lkdGg6IDU5MHB4OyB3aWR0aDogMTAwJTsiPgo8ZGl2PjxkaXYgc3R5bGU9InBhZGRpbmctdG9wOiAzMHB4OyI-PGEgaHJlZj1odHRwczovL2V4YW1wbGUudGVzdC9hIHRhcmdldD1fYmxhbms-PGltZyBhbHQ9Ikdvb2dsZSBQbGF5IiB0aXRsZT0iR29vZ2xlIFBsYXkiIHdpZHRoPTE2MiBzcmM9aHR0cHM6Ly9leGFtcGxlLnRlc3QvbG9nby5wbmc-PC9hPjwvZGl2PjwvZGl2Pgo8ZGl2PjxkaXYgc3R5bGU9InBhZGRpbmctbGVmdDogNTBweDsiPgo8ZGl2IHN0eWxlPSJtYXJnaW46IDIwcHggMHB4O2ZvbnQtc2l6ZTogMzBweDsiPgpUaGFuayB5b3U8L2Rpdj4KPGRpdiBzdHlsZT10ZXh0LWFsaWduOmxlZnQ-CjxkaXY-CllvdXIgc3Vic2NyaXB0aW9uIGZyb20gR29vZ2xlIENvbW1lcmNlIExpbWl0ZWQgb24gR29vZ2xlIFBsYXkgY29udGludWVzIGFuZCB5b3UmIzM5O3ZlIGJlZW4gY2hhcmdlZC4gPGEgaHJlZj1odHRwczovL2V4YW1wbGUudGVzdC9iIHRhcmdldD1fYmxhbms-TWFuYWdlIHlvdXIgc3Vic2NyaXB0aW9uczwvYT4KPGJyIGFyaWEtaGlkZGVuPXRydWU-PGJyIGFyaWEtaGlkZGVuPXRydWU-ClRvIGhlbHAga2VlcCB5b3VyIHN1YnNjcmlwdGlvbiBhY3RpdmUsIGFkZCBhIGJhY2t1cCBwYXltZW50IG1ldGhvZC48ZGl2IHN0eWxlPSJtYXJnaW4tYm90dG9tOiAzNnB4OyI-PC9kaXY-CjxkaXYgc3R5bGU9InRleHQtYWxpZ246IGNlbnRlcjsiPgo8YSB0YXJnZXQ9X2JsYW5rIGhyZWY9aHR0cHM6Ly9leGFtcGxlLnRlc3QvYz4KQWRkIGJhY2t1cCA8L2E-CjwvZGl2PjxkaXYgc3R5bGU9Im1hcmdpbi1ib3R0b206IDM2cHg7Ij48L2Rpdj4gPC9kaXY-CjxiciBhcmlhLWhpZGRlbj10cnVlPgo8ZGl2IHN0eWxlPSJtYXJnaW4tYm90dG9tOiAyMHB4O3RleHQtYWxpZ246bGVmdCI-CjxiPgpPcmRlciBudW1iZXI6IDwvYj4gU09QLjEyMzQtNTY3OC05MDEyLTM0NTY3Li4zPGJyPgo8Yj4KT3JkZXIgZGF0ZTogPC9iPiAxOSBKdWwgMjAyNiAxMjoxMjo1NCBDRVNUCjxicj48Yj4KWW91ciBhY2NvdW50OjwvYj4gcmVhZGVyQGV4YW1wbGUuY29tCjwvZGl2Pgo8L2Rpdj4KPGRpdj4KPGRpdj48L2Rpdj4KPHNwYW4-PC9zcGFuPgo8dGFibGUgcm9sZT1wcmVzZW50YXRpb24gc3R5bGU9IndpZHRoOjEwMCU7bWFyZ2luOjVweCAwIj4KPHRib2R5Pgo8dHI-Cjx0ZCBzdHlsZT0idGV4dC1hbGlnbjpsZWZ0O2ZvbnQtd2VpZ2h0OmJvbGQ7Ij4KSXRlbSA8L3RkPgo8dGQgc3R5bGU9InRleHQtYWxpZ246cmlnaHQ7Zm9udC13ZWlnaHQ6Ym9sZDsiIHdpZHRoPTcwPgpQcmljZSA8L3RkPgo8L3RyPgo8L3Rib2R5Pgo8L3RhYmxlPgo8ZGl2IHN0eWxlPSJib3JkZXItYm90dG9tOjFweCBzb2xpZCAjZWRlZGVkIj48L2Rpdj4KPHRhYmxlIHJvbGU9cHJlc2VudGF0aW9uIHN0eWxlPSJ3aWR0aDogMTAwJTttYXJnaW46IDVweCAwOyI-Cjx0cj4KPHRyPgo8dGQgc3R5bGU9InRleHQtYWxpZ246bGVmdDtwYWRkaW5nLXJpZ2h0OiAxMHB4Ij4KPHNwYW4-CjxzcGFuIGRpcj1sdHI-CjEwMCBHQiAoQ2xvdWRib3gpCjwvc3Bhbj4KKGJ5IENsb3VkYm94IExMQykKPC9zcGFuPiA8L3RkPgo8dGQgc3R5bGU9InRleHQtYWxpZ246cmlnaHQ7Ij4KPHNwYW4gaXRlbXByb3A9cHJpY2U-CjxzcGFuPgoxOSw5OSDigqwKPC9zcGFuPiA8L3NwYW4-CjwvdGQ-CjwvdHI-Cjx0cj4KPHRkIHN0eWxlPSJ0ZXh0LWFsaWduOmxlZnQ7cGFkZGluZy1yaWdodDoxMHB4Ij4KQXV0by1yZW5ld2luZyBzdWJzY3JpcHRpb24gPC90ZD4KPHRkIHN0eWxlPSJ0ZXh0LWFsaWduOiByaWdodDsiPjwvdGQ-CjwvdHI-CjwvdHI-PC90YWJsZT4KPGRpdiBzdHlsZT0iYm9yZGVyLWJvdHRvbTogMXB4IHNvbGlkICNFREVERUQ7Ij48L2Rpdj4KPHRhYmxlIHJvbGU9cHJlc2VudGF0aW9uIHN0eWxlPSJ3aWR0aDoxMDAlO21hcmdpbjo1cHggMCI-Cjx0cj4KPHRkIHN0eWxlPSJ0ZXh0LWFsaWduOnJpZ2h0OyIgd2lkdGg9MTUwIGNvbHNwYW49Mj4KPHNwYW4gZGlyPWxlZnQ-VG90YWw8L3NwYW4-OiA8c3Bhbj4KPHNwYW4gZGlyPWx0cj4xOSw5OSDigqw8L3NwYW4-Cjwvc3Bhbj4KPC90ZD4KPC90cj4KPHRyPgo8dGQgc3R5bGU9InRleHQtYWxpZ246cmlnaHQ7IiB3aWR0aD0xNTAgY29sc3Bhbj0yPihJbmNsdWRlcyBWQVQgb2YgMyw2MCDigqwpPC90ZD4KPC90cj4KPC90YWJsZT4KPGRpdiBzdHlsZT0iYm9yZGVyLWJvdHRvbToxcHggc29saWQgI2VkZWRlZCI-PC9kaXY-Cjx0YWJsZSByb2xlPXByZXNlbnRhdGlvbiBzdHlsZT0id2lkdGg6MTAwJTsiPgo8dHI-Cjx0ZCBzdHlsZT0idGV4dC1hbGlnbjpsZWZ0O2ZvbnQtd2VpZ2h0OmJvbGQ7dmVydGljYWwtYWxpZ246dG9wIj4KUGF5bWVudCBtZXRob2Q6IDwvdGQ-Cjx0ZD4KPHRhYmxlIHJvbGU9cHJlc2VudGF0aW9uIHN0eWxlPSJtYXJnaW4tbGVmdDphdXRvOyI-Cjx0Ym9keT4KPHRyPgo8dGQgc3R5bGU9InRleHQtYWxpZ246cmlnaHQiPgpWaXNhLTEyMzQKPC90ZD4KPC90cj4KPC90Ym9keT4KPC90YWJsZT4KPC90ZD4KPC90cj4KPC90YWJsZT4KPC9kaXY-CjxkaXYgc3R5bGU9Im1hcmdpbjoyMHB4IDAiPgo8cD4KR29vZ2xlIENvbW1lcmNlIExpbWl0ZWQKPGJyIGFyaWEtaGlkZGVuPXRydWU-CkdvcmRvbiBIb3VzZQo8YnIgYXJpYS1oaWRkZW49dHJ1ZT4KRHVibGluIDQKPGJyIGFyaWEtaGlkZGVuPXRydWU-CklyZWxhbmQKPGJyIGFyaWEtaGlkZGVuPXRydWU-PC9wPjxwPgo8Yj5XaXRoZHJhd2FsIHJpZ2h0czo8L2I-IFBsZWFzZSBmaW5kIGluZm9ybWF0aW9uIG9uIHRoZSByaWdodCBvZiB3aXRoZHJhd2FsIGluIHRoZSBhdHRhY2hlZCBUZXJtcyBvZiBTZXJ2aWNlLjwvcD4KPHA-CjxiPlJlZnVuZHM6PC9iPiBJZiB5b3VyIHB1cmNoYXNlIGRvZXNu4oCZdCB3b3JrIHByb3Blcmx5IG9yIGRvZXNu4oCZdCBtYXRjaCBpdHMgZGVzY3JpcHRpb24gb24gR29vZ2xlIFBsYXksIHlvdSBjYW4gPGEgaHJlZj1odHRwczovL2V4YW1wbGUudGVzdC9kIHRhcmdldD1fYmxhbms-cmVxdWVzdCBhIHJlZnVuZCBvbiB0aGUgR29vZ2xlIFBsYXkgd2Vic2l0ZTwvYT4uPC9wPgo8L2Rpdj4KPGRpdiBzdHlsZT0ibWFyZ2luOiA0OHB4IDAgMjBweCAwOyBmb250LXNpemU6IDEwcHg7Ij4KQnkgc3Vic2NyaWJpbmcsIHlvdSBhdXRob3Jpc2UgdXMgdG8gY2hhcmdlIHlvdSB0aGUgc3Vic2NyaXB0aW9uIGNvc3QgKGFzIGRlc2NyaWJlZCBhYm92ZSkgYXV0b21hdGljYWxseSwgY2hhcmdlZCB0byB0aGUgcGF5bWVudCBtZXRob2QgcHJvdmlkZWQgdW50aWwgY2FuY2VsbGVkLiA8YSBocmVmPWh0dHBzOi8vZXhhbXBsZS50ZXN0L2U-TGVhcm4gaG93IHRvIGNhbmNlbDwvYT4uIEtlZXAgdGhpcyBmb3IgeW91ciByZWNvcmRzLjxiciBhcmlhLWhpZGRlbj10cnVlPjxiciBhcmlhLWhpZGRlbj10cnVlPgo8L2Rpdj4KPGRpdiBzdHlsZT0ibWFyZ2luOiAyMHB4IDAgMDsgZm9udC1zaXplOiAxMHB4OyI-ClZpZXcgdGhlIEdvb2dsZSBQbGF5IDxhIGhyZWY9aHR0cHM6Ly9leGFtcGxlLnRlc3QvZiB0YXJnZXQ9X2JsYW5rPlJlZnVuZCBQb2xpY3k8L2E-IGFuZCB0aGUgPGEgaHJlZj1odHRwczovL2V4YW1wbGUudGVzdC9nIHRhcmdldD1fYmxhbms-VGVybXMgb2YgU2VydmljZTwvYT4uPC9kaXY-CjwvZGl2Pgo8L2Rpdj4KPC9ib2R5Pgo8L2h0bWw-"}}]}, {"mimeType": "text/html", "filename": "Terms_of_Service_it_it.html", "body": {"data": "PGh0bWw-PGJvZHk-PGgxPlRlcm1zIG9mIFNlcnZpY2U8L2gxPjxwPlRoZXNlIHRlcm1zIGdvdmVybiByZWZ1bmRzLCBjYW5jZWxsYXRpb24gYW5kIHN1YnNjcmlwdGlvbnMuPC9wPjwvYm9keT48L2h0bWw-"}}, {"mimeType": "text/html", "filename": "Terms_of_Service_it_it.html", "body": {"data": "PGh0bWw-PGJvZHk-PGgxPlRlcm1zIG9mIFNlcnZpY2U8L2gxPjxwPlRoZXNlIHRlcm1zIGdvdmVybiByZWZ1bmRzLCBjYW5jZWxsYXRpb24gYW5kIHN1YnNjcmlwdGlvbnMuPC9wPjwvYm9keT48L2h0bWw-"}}]}}
"""#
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
        finder.reportDirectory = nil
        let window = MailScanWindow(now: Date(timeIntervalSince1970: 1_796_126_400), calendar: Calendar(identifier: .gregorian))
        var gmail = reader { _ in "fixture-resume" }
        gmail.sleepForRetry = { _ in }
        do {
            try await finder.scanGmail(gmail, window: window)
            Issue.record("Expected a transient Gmail quota failure")
        } catch let error as GmailAPIError {
            #expect(error.isRateLimited && !error.needsReconnect)
        }
        // Listing finished; the first header was read, the second hit the quota.
        #expect(finder.total == 2 && finder.checked == 0 && finder.skipped == 0)
        #expect(FixtureGmail.requests.count(first) == 1)
        let quotaAttempts = FixtureGmail.requests.count(second)
        #expect(quotaAttempts > 1)

        FixtureGmail.requests.release(second)
        try await finder.scanGmail(gmail, window: window, resuming: true)
        #expect(finder.total == 2 && finder.checked == 2 && finder.skipped == 0)
        // One header read and one full read each: nothing read before the pause is read again.
        #expect(FixtureGmail.requests.count(first) == 2)
        #expect(FixtureGmail.requests.count(second) == quotaAttempts + 2)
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
        let period = DateInterval(start: now.addingTimeInterval(-3600), end: now)
        let query = GmailReader.query(in: period)
        #expect(query.contains("subject:ricevuta"))
        #expect(GmailReader.query(in: period, scope: .receiptPhrases(part: 0)).contains("\"amount paid\""))
        #expect(GmailReader.query(in: period, scope: .billingAttachments).contains("filename:invoice"))
        for scope in GmailReader.SearchScope.allCases {
            let text = GmailReader.query(in: period, scope: scope)
            #expect(!text.localizedCaseInsensitiveContains("basic-fit"))
        }
        #expect(GmailReader.hasReceiptDetail("Amount paid $20.00"))
        #expect(GmailReader.hasReceiptDetail("Your subscription renews on Friday."))
        #expect(!GmailReader.hasReceiptDetail("Invoice paid. Total €24."))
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

    @Test func invoicePDFsUnderAGenericTypeAreReadByName() async throws {
        let reader = reader()
        let (octet, _) = try await reader.message("octetinvoice")
        #expect(octet.body.contains("Totale da pagare 29,90 €") && octet.body.contains("Gentile cliente"))
        #expect(octet.receiptSections?.contains { $0.contains("Totale da pagare 29,90 €") } == true)
        #expect(octet.pdfCount == 1 && (octet.pdfCharacters ?? 0) >= "Totale da pagare 29,90 €".count)
        // Bytes that are not a PDF are never parsed, whatever the name.
        let (junk, _) = try await reader.message("octetjunk")
        #expect(!junk.body.contains("Totale da pagare") && junk.body.contains("Gentile cliente"))
        #expect(junk.pdfCount == 0 && junk.pdfCharacters == 0)
        // A declared PDF type still works, with an upper-case extension.
        let (declared, _) = try await reader.message("declaredinvoice")
        #expect(declared.body.contains("Totale da pagare 29,90 €") && declared.pdfCount == 1)
        // A PDF named as no billing document is read only when the scope reads every PDF.
        let (unnamed, _) = try await reader.message("octetunnamed")
        #expect(!unnamed.body.contains("Totale da pagare") && unnamed.pdfCount == 0)
        let (all, _) = try await reader.message("octetunnamed", readAllPDFs: true)
        #expect(all.body.contains("Totale da pagare 29,90 €") && all.pdfCount == 1)
        #expect(MailReader.isBillingDocument("FATTURA_2026_61_AB01234567.pdf"))
    }

    @Test func htmlAlternativeIsNotAppendedWhenThePlainPartAlreadySaysIt() async throws {
        let (message, _) = try await reader().message("playeea")
        func occurrences(_ needle: String) -> Int { message.body.components(separatedBy: needle).count - 1 }
        #expect(occurrences("SOP.1234-5678-9012-34567..3") == 1)
        #expect(occurrences("100 GB (Cloudbox)") == 1)
        #expect(occurrences("Total") == 1)
        #expect(message.receiptSections?.count == 2)
        #expect(message.body.count < 1_600)
        // Wrapping, spacing and punctuation do not make a line new; a missing amount or date does.
        let plain = "Your plan renews on 4 Dec 2026.\nTotal: 9,99 € — thanks for\nbeing with us."
        #expect(GmailReader.mergeAlternative(plain, "Your plan renews on\n4 Dec 2026 .\nTotal :\n9,99 €\nthanks for being with us") == plain)
        let merged = GmailReader.mergeAlternative(plain, "Total : 9,99 €\nVAT: 1,80 €\nNext charge: 4 Jan 2027\nFollow us")
        #expect(merged == plain + "\nVAT: 1,80 €\nNext charge: 4 Jan 2027")
        // Appended lines keep the labels between and just before them.
        let renewal = GmailReader.mergeAlternative(
            "Hi Sam,\nyour Orbita Premium plan renewed on 4 December 2026 and we charged\nyour card EUR 9.99. Manage your plan at\nhttps://orbita.example/account",
            "Hi Sam,\nyour Orbita Premium plan renewed on 4 December 2026 and we charged your card EUR 9.99. Manage your plan at\nOrbita account\nManage your subscription\nNext billing date\n4 January 2027\nFollow us on social")
        #expect(renewal.hasSuffix("https://orbita.example/account\nManage your subscription\nNext billing date\n4 January 2027"))
        let order = GmailReader.mergeAlternative(
            "Thanks for your order. Total: $24.00. View the full receipt online.",
            "Thanks for your order.\nItem\nPrice\nStudio plan (monthly)\n$20.00\nTax\n$4.00\nTotal\n$24.00\nPaid with Visa 4242")
        let appended = order.components(separatedBy: "\n").dropFirst().filter { $0 != "Price" }
        #expect(appended == ["Studio plan (monthly)", "$20.00", "Tax", "$4.00"])
        // A bare value takes the short label just before it.
        #expect(GmailReader.mergeAlternative("Your plan renews soon. Charged €5.00.", "Intro\nNext billing date\n4 January 2027\nFooter")
            == "Your plan renews soon. Charged €5.00.\nNext billing date\n4 January 2027")
        // A plain part with no amount at all is a stub: the HTML is kept whole.
        #expect(GmailReader.mergeAlternative("View your receipt online.", "Example Plus\nAmount paid $20.00").contains("Example Plus"))
    }

    @Test func mergingALongPlainPartWithManyTableRowsIsFast() {
        let sentence = "Your Example Cloud plan stays active while the card on file keeps working and every monthly charge of €9.99 is listed in your account history page."
        let words = String(repeating: sentence + " ", count: 450).split(separator: " ")
        let plain = stride(from: 0, to: words.count, by: 12).map { words[$0..<min($0 + 12, words.count)].joined(separator: " ") }
            .joined(separator: "\n")
        let months = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]
        let rows = (0..<2_000).map { "Item \($0)\n€\($0 / 10).\($0 % 10)5\n\(1 + $0 % 28) \(months[$0 % 12]) \(2020 + $0 % 7)" }
            .joined(separator: "\n")
        #expect(plain.count > 60_000)
        let started = ContinuousClock.now
        let merged = GmailReader.mergeAlternative(plain, rows)
        let elapsed = started.duration(to: .now)
        #expect(merged.count > plain.count)
        #expect(elapsed < .milliseconds(1_500), "\(elapsed)")
    }

    @Test func receiptCopiesKeepEveryMIMESection() async throws {
        let (message, _) = try await reader().message("multipartreceipt")
        #expect(message.receiptSections?.count == 3)
        #expect(message.body.contains("Amount paid €12.00"))
    }

    @Test @MainActor func gmailScanFollowsPageTokensDeduplicatesAndSurvivesRemovedMessages() async throws {
        let finder = MailFinder()
        finder.reportDirectory = nil
        let window = MailScanWindow(now: Date(timeIntervalSince1970: 1_796_126_400), calendar: Calendar(identifier: .gregorian))
        let query = GmailReader.query(in: try #require(window.months.last), scope: .subscriptions)
        #expect(query.contains("after:\(Int(window.start.timeIntervalSince1970) - 1)"))
        #expect(query.contains("subject:abbonamento"))
        #expect(!query.contains("in:inbox"))
        try await finder.scanGmail(reader(), window: window)
        // Three Play messages, two PayPal payments, one welcome mail and two removed messages.
        #expect(finder.total == 8 && finder.checked == 6 && finder.skipped == 2)
        #expect(finder.skipReasons == ["Message or attachment unavailable": 2])
        let google = try #require(finder.candidates.first { $0.evidence.contains { $0.channel == .googlePlay } })
        #expect(google.status == .cancelledWithAccess && google.evidence.count == 3)
        #expect(google.prefill.status == .cancelled && google.prefill.endsOn == BillingDay(isoDate: "2027-07-19"))
        #expect(google.price == Decimal(string: "19.99") && google.cycle == .yearly)
        // The fixture finder has no account address, so links are left out; with one, each message links to itself.
        let source = MailFinder.gmailSource(reader(), window: window, account: "tester@example.test")
        #expect(source.sourceURL("playpaid")?.absoluteString.hasSuffix("#all/playpaid") == true)
        let hosting = try #require(finder.candidates.first { $0.merchant.name == "Example Hosting" })
        #expect(hosting.cycle == .yearly && hosting.price == Decimal(string: "18.29"))
    }

    @Test func headerFetchReadsMetadataOnlyAtTwentyUnits() async throws {
        let gmail = reader()
        let header = try await gmail.header("headerOnly")
        #expect(header.id == "headerOnly" && header.sender == "Example Studio <billing@example.com>")
        #expect(header.subject == "Your receipt #4411" && header.snippet.contains("€12.00"))
        #expect(header.date.timeIntervalSince1970 == 1_793_793_600)
        #expect(header.to == "Tester <tester@example.test>")
        let query = FixtureGmail.requests.query("headerOnly")
        #expect(query.filter { $0.name == "format" }.map(\.value) == ["metadata"])
        #expect(query.filter { $0.name == "metadataHeaders" }.compactMap(\.value) == ["From", "Subject", "Date", "To"])
        #expect(await gmail.chargedUnits() == GmailQuota.headerRead)
        _ = try await gmail.message("sample")
        #expect(FixtureGmail.requests.query("sample").contains(URLQueryItem(name: "format", value: "full")))
        #expect(await gmail.chargedUnits() == GmailQuota.headerRead + GmailQuota.fullRead)
        #expect(GmailReader.quotaCost(path: ["messages", "x"], query: [URLQueryItem(name: "format", value: "minimal")]).units == 20)
        #expect(GmailReader.quotaCost(path: ["messages"], query: []).units == 5)
        #expect(GmailReader.quotaCost(path: ["messages", "x", "attachments", "y"], query: []).units == 20)
    }

    @Test func searchQueriesStayShortAndCoverSevenLanguages() throws {
        let window = MailScanWindow(now: Date(timeIntervalSince1970: 1_796_126_400), calendar: Calendar(identifier: .gregorian))
        var all = ""
        for scope in GmailReader.SearchScope.allCases {
            let query = GmailReader.query(in: window.extendedHistory, scope: scope)
            let quoted = query.filter { $0 == "\"" }.count / 2
            print("Gmail query \(scope): \(query.count) characters, \(quoted) quoted phrases\n\(query)")
            #expect(query.count <= GmailReader.maxQueryLength, "\(scope)")
            // Subject phrases count too: the limit is per query, whatever operator holds the phrase.
            #expect(quoted <= GmailReader.maxQuotedPhrases, "\(scope)")
            #expect(query.contains("-in:sent -in:drafts"))
            all += query
        }
        let byLanguage = [["subject:receipt", "subject:subscription", "subject:cancelled", "subject:\"direct debit\"", "\"per month\""],
                          ["subject:ricevuta", "subject:abbonamento", "subject:disdetta", "subject:\"addebito diretto\"", "\"al mese\""],
                          ["subject:facture", "subject:abonnement", "subject:résiliation", "subject:prélèvement", "\"par mois\""],
                          ["subject:rechnung", "subject:verlängerung", "subject:kündigung", "subject:lastschrift", "\"pro Monat\""],
                          ["subject:recibo", "subject:suscripción", "subject:cancelación", "subject:domiciliación", "\"al mes\""],
                          ["subject:factuur", "subject:lidmaatschap", "subject:opzegging", "subject:incasso", "\"per maand\""],
                          ["subject:fatura", "subject:assinatura", "subject:cancelamento", "subject:\"débito direto\"", "\"por mês\""]]
        for terms in byLanguage { for term in terms { #expect(all.contains(term), "\(term)") } }

        func groups(_ query: String) -> [String] {
            query.split(separator: "{").dropFirst().map { $0.split(separator: "}").first.map(String.init) ?? "" }
        }
        let documents = groups(GmailReader.query(in: window.extendedHistory, scope: .enrolmentDocuments))
        #expect(documents.count == 1 && documents[0].split(separator: " ").allSatisfy { $0.hasPrefix("filename:") })
        for scope in GmailReader.SearchScope.enrolment {
            guard case .enrolmentWelcome = scope else { continue }
            let welcome = groups(GmailReader.query(in: window.extendedHistory, scope: scope))
            #expect(welcome.count == 2 && welcome[0].contains("subject:welcome") && welcome[0].contains("subject:bienvenue"))
            #expect(!welcome[1].contains(":") && welcome[1].hasPrefix("\""), "Cadence phrases only, no attachment or mandate terms")
        }
        let mandates = groups(GmailReader.query(in: window.extendedHistory, scope: .enrolmentMandates))
        #expect(mandates.count == 1 && mandates[0].contains("subject:sepa") && !mandates[0].contains("filename:"))

        let scopes = window.gmailScopes
        #expect(scopes.filter { $0.0 == window.extendedHistory }.map(\.1) == GmailReader.SearchScope.enrolment)
        #expect(scopes.filter { $0.0 == window.playHistory }.map(\.1) == [.googlePlay, .merchantOfRecord, .payPal])
        #expect(scopes.filter { $0.0 == window.recentHistory }.map(\.1) == GmailReader.SearchScope.recentBilling)
        #expect(scopes.count == 3 + GmailReader.SearchScope.enrolment.count + GmailReader.SearchScope.recentBilling.count)
        #expect(Set(scopes.map(\.1)) == Set(GmailReader.SearchScope.allCases))
    }

    @Test func olderQueryAddsSubjectKeywordGroupsWhenProvided() throws {
        let period = DateInterval(start: Date(timeIntervalSince1970: 1_700_000_000), end: Date(timeIntervalSince1970: 1_730_000_000))
        let plain = try #require(GmailReader.olderQuery(from: "billing@example.test", in: period))
        let scoped = try #require(GmailReader.olderQuery(from: "billing@example.test", in: period, subjectGroups: [["invoice", "receipt"], ["renewal"]]))
        #expect(scoped.hasPrefix(plain + " "))
        #expect(scoped.contains("subject:invoice"))
        #expect(scoped.contains("subject:receipt"))
        #expect(scoped.contains("subject:renewal"))
        #expect(GmailReader.olderQuery(from: "billing@example.test", in: period, subjectGroups: []) == plain)
    }

    /// A small local model of Gmail search: `{}` groups are alternatives, items are ANDed, words
    /// match whole tokens. It checks what the queries are built to find, not Gmail itself.
    private struct LocalMail {
        let subject: String
        var body = ""
        var filenames: [String] = []

        private static func words(_ text: String) -> [String] {
            text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        }
        private static func contains(_ haystack: [String], _ needle: [String]) -> Bool {
            guard !needle.isEmpty, haystack.count >= needle.count else { return false }
            return (0...(haystack.count - needle.count)).contains { Array(haystack[$0..<$0 + needle.count]) == needle }
        }

        func matches(_ query: String) -> Bool {
            var items = [[String]]()
            var group: [String]?
            var term = ""
            var quoted = false
            func flush() {
                guard !term.isEmpty else { return }
                if group != nil { group!.append(term) } else { items.append([term]) }
                term = ""
            }
            for character in query {
                switch character {
                case "\"": quoted.toggle(); term.append(character)
                case " " where !quoted: flush()
                case "{" where !quoted: group = []
                case "}" where !quoted: flush(); items.append(group ?? []); group = nil
                default: term.append(character)
                }
            }
            flush()
            return items.allSatisfy { alternatives in alternatives.contains(where: matchesTerm) }
        }

        private func matchesTerm(_ term: String) -> Bool {
            if term.hasPrefix("after:") || term.hasPrefix("before:") || term.hasPrefix("-in:") { return true }
            let (field, value) = term.contains(":") && !term.hasPrefix("\"") ?
                (String(term.prefix { $0 != ":" }), String(term.drop { $0 != ":" }.dropFirst())) : ("", term)
            let needle = Self.words(value.replacingOccurrences(of: "\"", with: ""))
            switch field {
            case "subject": return Self.contains(Self.words(subject), needle)
            case "filename": return filenames.contains { Self.contains(Self.words($0), needle) }
            case "": return Self.contains(Self.words(subject + " " + body), needle)
            default: return false
            }
        }
    }

    @Test func enrolmentScopesFindSignUpsThatNeverSendReceipts() {
        let window = MailScanWindow(now: Date(timeIntervalSince1970: 1_796_126_400), calendar: Calendar(identifier: .gregorian))
        func scopes(finding mail: LocalMail) -> [GmailReader.SearchScope] {
            GmailReader.SearchScope.allCases.filter { mail.matches(GmailReader.query(in: window.extendedHistory, scope: $0)) }
        }
        let welcome = LocalMail(subject: "Bienvenue chez Club Example",
                                body: "Ton abonnement Comfort : 29,99 € toutes les 4 semaines. Premier paiement à l'inscription.")
        #expect(scopes(finding: welcome).contains { if case .enrolmentWelcome = $0 { true } else { false } })
        let contract = LocalMail(subject: "Merci de vous joindre à nous !", body: "Voici ton contrat.", filenames: ["contrat-adhesion.pdf"])
        #expect(scopes(finding: contract) == [.enrolmentDocuments])
        let mandate = LocalMail(subject: "Your Direct Debit mandate is confirmed", body: "Reference EX-1234.")
        #expect(scopes(finding: mandate).contains(.enrolmentMandates))
        let newsletter = LocalMail(subject: "Welcome to the Garden Notes newsletter", body: "Every week we send you planting tips.")
        #expect(!scopes(finding: newsletter).contains { $0.readsAllPDFs })
        let receipt = LocalMail(subject: "Your receipt", body: "Amount paid €9.99", filenames: ["invoice-12.pdf"])
        #expect(Set(scopes(finding: receipt)).isSuperset(of: [.billing, .billingAttachments, .receiptPhrases(part: 0)]))
    }

    @Test func olderMailQueryNamesOnePlainSender() {
        let period = DateInterval(start: Date(timeIntervalSince1970: 1_600_000_000), end: Date(timeIntervalSince1970: 1_700_000_000))
        #expect(GmailReader.olderQuery(from: "Billing@Lumenbox.test", in: period) ==
                "from:billing@lumenbox.test after:1599999999 before:1700000000 -in:sent -in:drafts")
        for unsafe in ["a b@x.test", "x@y.test OR subject:z", "{a@b.test}", "\"a\"@b.test", "not-an-address"] {
            #expect(GmailReader.olderQuery(from: unsafe, in: period) == nil, "\(unsafe)")
        }
    }

    @Test func mandateScopeNeedsDirectDebitMeaning() {
        let window = MailScanWindow(now: Date(timeIntervalSince1970: 1_796_126_400), calendar: Calendar(identifier: .gregorian))
        let query = GmailReader.query(in: window.extendedHistory, scope: .enrolmentMandates)
        func finds(_ subject: String) -> Bool { LocalMail(subject: subject).matches(query) }
        // Everyday words in a daily digest.
        for subject in ["Il mandato del sindaco e le nuove nomine", "Incasso record per il museo civico",
                        "Prélèvement à la source : ce qui change", "Fin du mandat pour le président du club",
                        "Mandate renewal for the city council", "Mandat des Ausschusses verlängert"] {
            #expect(!finds(subject), "\(subject)")
        }
        for subject in ["Conferma mandato di addebito", "Il tuo mandato SEPA è attivo", "Votre mandat de prélèvement SEPA",
                        "Confirmation de prélèvement automatique", "Ihr SEPA-Lastschriftmandat", "Bevestiging automatische incasso",
                        "Your Direct Debit mandate is confirmed", "Domiciliazione bancaria attivata", "Confirmación de domiciliación",
                        "Machtiging ontvangen", "Débito direto autorizado", "Einzugsermächtigung erteilt"] {
            #expect(finds(subject), "\(subject)")
        }
        let quoted = query.filter { $0 == "\"" }.count / 2
        #expect(quoted <= GmailReader.maxQuotedPhrases && query.count <= GmailReader.maxQueryLength)
        for word in ["subject:mandato ", "subject:mandat ", "subject:mandate ", "subject:incasso ", "subject:prélèvement ", "subject:prelevement "] {
            #expect(!query.contains(word), "\(word)")
        }
    }

    @Test func signUpConfirmationsWithANeutralSubjectAreListed() {
        let window = MailScanWindow(now: Date(timeIntervalSince1970: 1_796_126_400), calendar: Calendar(identifier: .gregorian))
        func recentScopes(finding mail: LocalMail) -> [GmailReader.SearchScope] {
            GmailReader.SearchScope.recentBilling.filter { mail.matches(GmailReader.query(in: window.months[0], scope: $0)) }
        }
        let signUp = LocalMail(subject: "Lumen Notes - Your new plan", body: """
            You've successfully subscribed to Lumen Notes Plus. Your subscription will automatically renew monthly. \
            Order number 0000-1111 Total: $24.40 Payment method Visa-0000. By subscribing, you authorize us to charge \
            you the subscription cost automatically.
            """)
        #expect(!recentScopes(finding: signUp).isEmpty)
        for body in ["Il tuo piano si rinnova automaticamente ogni mese.", "Votre abonnement se renouvelle automatiquement.",
                     "Ihr Abo verlängert sich automatisch um einen Monat.", "Tu plan se renueva automáticamente.",
                     "Je abonnement wordt automatisch verlengd.", "Seu plano renova automaticamente.",
                     "This is an auto-renewing subscription.", "Your plan renews automatically each year."] {
            #expect(!recentScopes(finding: LocalMail(subject: "Your new plan", body: body)).isEmpty, "\(body)")
        }
        // A newsletter footer is not a commitment.
        let newsletter = LocalMail(subject: "Garden Notes weekly", body: "Manage your subscription or unsubscribe at any time.")
        #expect(recentScopes(finding: newsletter).isEmpty)
    }

    @Test func payPalSharesTheAppStoreWindowAndEnrolmentKeepsFourYears() throws {
        let window = MailScanWindow(now: Date(timeIntervalSince1970: 1_796_126_400), calendar: Calendar(identifier: .gregorian))
        let scopes = window.gmailScopes
        #expect(scopes.first { $0.1 == .payPal }?.0 == window.playHistory)
        #expect(scopes.filter { $0.1.readsAllPDFs }.allSatisfy { $0.0 == window.extendedHistory })
        #expect(window.extendedHistory.start < window.playHistory.start)
    }

    @Test func implausibleResultSetsAreFlaggedPerScopeAndWindow() throws {
        let window = MailScanWindow(now: Date(timeIntervalSince1970: 1_796_126_400), calendar: Calendar(identifier: .gregorian))
        let month = try #require(window.months.first)
        func page(_ estimate: Int?) -> GmailReader.Page {
            let json = estimate.map { #"{"messages":[{"id":"a"}],"resultSizeEstimate":\#($0)}"# } ?? #"{"messages":[{"id":"a"}]}"#
            return try! JSONDecoder().decode(GmailReader.Page.self, from: Data(json.utf8))
        }
        #expect(page(4_201).resultSizeEstimate == 4_201 && page(nil).resultSizeEstimate == nil)
        #expect(!GmailReader.isImplausible(page(nil), scope: .billing, in: month))
        #expect(!GmailReader.isImplausible(page(140), scope: .receiptPhrases(part: 1), in: month))
        #expect(GmailReader.isImplausible(page(4_000), scope: .receiptPhrases(part: 1), in: month))
        #expect(GmailReader.isImplausible(page(10_000), scope: .billing, in: DateInterval(start: window.start, end: window.end)))
        #expect(!GmailReader.isImplausible(page(700), scope: .payPal, in: window.extendedHistory))
        #expect(!GmailReader.isImplausible(page(2_500), scope: .payPal, in: window.extendedHistory))
        #expect(GmailReader.isImplausible(page(20_000), scope: .payPal, in: window.extendedHistory))
        #expect(!GmailReader.isImplausible(page(18), scope: .enrolmentDocuments, in: window.extendedHistory))
        #expect(GmailReader.isImplausible(page(1_500), scope: .enrolmentWelcome(part: 0), in: window.extendedHistory))
        for scope in GmailReader.SearchScope.allCases {
            print("Plausible result limit \(scope): \(GmailReader.plausibleResultLimit(scope: scope, in: month)) per month window, \(GmailReader.plausibleResultLimit(scope: scope, in: window.extendedHistory)) over four years")
        }
    }

    @Test func intermediaryTableAgreesWithTheMerchantResolver() {
        for entry in MerchantResolver.intermediarySenders {
            for address in entry.sender.contains("@") ? [entry.sender] : ["billing@" + entry.sender, "billing@mail." + entry.sender] {
                let sender = "Receipts <\(address)>"
                #expect(GmailReader.paymentIntermediary(forSender: sender)?.channel == entry.channel, "\(address)")
                #expect(MerchantResolver.channel(forSender: sender) == entry.channel, "\(address)")
                #expect(MailTriage.isIntermediary(sender), "\(address)")
            }
            let query = GmailReader.query(in: DateInterval(start: .now, duration: 60), scope: entry.channel == .payPal ? .payPal :
                                            entry.channel == .googlePlay ? .googlePlay : .merchantOfRecord)
            #expect(query.contains("from:" + entry.sender))
        }
        #expect(GmailReader.paymentIntermediary(forSender: "PayPal <service@paypal.com.evil.test>") == nil)
        #expect(GmailReader.paymentIntermediary(forSender: "Stripe <receipts@notstripe.com>") == nil)
        #expect(GmailReader.paymentIntermediary(forSender: "stripe.com <someone@example.com>") == nil)
        #expect(GmailReader.paymentIntermediary(forSender: "Google <support@google.com>") == nil)
    }

    @Test func contractAttachmentsAreReadForAnySender() async throws {
        let (message, _) = try await reader().message("contractmessage")
        #expect(message.body.contains("SEPA direct debit"))
        #expect(!message.body.contains("Contract terms signed"))
        let (enrolment, _) = try await reader().message("contractmessage", readAllPDFs: true)
        #expect(enrolment.body.contains("SEPA direct debit") && enrolment.body.contains("Contract terms signed"))
    }
}
