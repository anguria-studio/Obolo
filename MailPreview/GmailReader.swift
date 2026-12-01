import Foundation
import CoreFoundation
import OSLog

struct GmailAPIError: LocalizedError {
    let status: Int
    let diagnosticReason: String

    init(status: Int, data: Data) {
        self.status = status
        struct Envelope: Decodable {
            struct Entry: Decodable {
                struct Detail: Decodable {
                    var reason: String?
                    var metadata: [String: String]?
                }
                var errors: [Detail]?
                var details: [Detail]?
            }
            var error: Entry?
        }
        let error = try? JSONDecoder().decode(Envelope.self, from: data).error
        let details = (error?.errors ?? []) + (error?.details ?? [])
        // Log only known machine-readable reasons. Google's free text can contain
        // project, account and resource identifiers.
        let reasons = Set(details.compactMap(\.reason).map { $0.replacingOccurrences(of: "_", with: "").lowercased() })
        let dailyQuota = details.contains {
            $0.metadata?["quota_limit"]?.localizedCaseInsensitiveContains("perday") == true
        }
        if dailyQuota || reasons.contains("dailylimitexceeded") { diagnosticReason = "dailyLimitExceeded" }
        else if !reasons.isDisjoint(with: ["insufficientpermissions", "accesstokenscopeinsufficient"]) { diagnosticReason = "insufficientPermissions" }
        else if reasons.contains("domainpolicy") { diagnosticReason = "domainPolicy" }
        else if !reasons.isDisjoint(with: ["accessnotconfigured", "servicedisabled"]) { diagnosticReason = "serviceDisabled" }
        else if reasons.contains("userratelimitexceeded") { diagnosticReason = "userRateLimitExceeded" }
        else if reasons.contains("ratelimitexceeded") { diagnosticReason = "rateLimitExceeded" }
        else if reasons.contains("quotaexceeded") { diagnosticReason = "quotaExceeded" }
        else if reasons.contains("autherror") { diagnosticReason = "authError" }
        else if reasons.contains("forbidden") { diagnosticReason = "forbidden" }
        else { diagnosticReason = "unspecified" }
    }

    var needsReconnect: Bool { status == 401 || (status == 403 && diagnosticReason == "insufficientPermissions") }

    var isRateLimited: Bool {
        guard diagnosticReason != "dailyLimitExceeded" else { return false }
        return status == 429 || (status == 403 && ["rateLimitExceeded", "userRateLimitExceeded", "quotaExceeded"].contains(diagnosticReason))
    }

    var canRetryLater: Bool { isRateLimited || diagnosticReason == "dailyLimitExceeded" || (500...599).contains(status) }

    var errorDescription: String? {
        if needsReconnect { return "Reconnect Gmail and grant read-only access to continue." }
        if isRateLimited { return "Gmail is limiting requests. Resume the scan in a few minutes." }
        switch (status, diagnosticReason) {
        case (_, "dailyLimitExceeded"): return "Obolo reached Google’s daily Gmail quota. Resume after the quota resets."
        case (403, "domainPolicy"): return "This Google account’s organization blocks Gmail access for Obolo."
        case (403, "serviceDisabled"): return "The Gmail API is disabled for Obolo’s Google Cloud project."
        case (403, _): return "Google refused this Gmail request (HTTP 403, \(diagnosticReason))."
        case (404, _): return "This message is no longer available in Gmail."
        case (500...599, _): return "Gmail is temporarily unavailable. Resume the scan in a few minutes."
        default: return "Gmail returned an error (HTTP \(status))."
        }
    }
}

// Full message reads cost 60 units, attachments 20 and list requests 5. Space
// starts with a little headroom under the per-user budget of 6,000 units/minute.
private actor GmailRequestPacer {
    private var nextStart = ContinuousClock.now

    func wait(units: Int) async throws {
        let start = max(nextStart, ContinuousClock.now)
        nextStart = start.advanced(by: .milliseconds(units * 11))
        try await ContinuousClock().sleep(until: start)
    }
}

struct GmailReader: Sendable {
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "studio.anguria.obolo.mailpreview", category: "GmailAPI")
    private let pacer = GmailRequestPacer()
    let token: @Sendable (Bool) async throws -> String
    let session: URLSession
    var onRetry: @Sendable (Int) async -> Void = { _ in }
    var sleepForRetry: @Sendable (Int) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }

    init(session: URLSession = URLSession(configuration: .ephemeral),
         token: @escaping @Sendable (Bool) async throws -> String) {
        self.token = token
        self.session = session
    }

    struct Page: Decodable {
        struct Item: Decodable { let id: String }
        let messages: [Item]?
        let nextPageToken: String?
    }

    func account() async throws -> String {
        struct Profile: Decodable { let emailAddress: String }
        let profile: Profile = try await get(["profile"], ["fields": "emailAddress"])
        return profile.emailAddress
    }

    enum SearchScope { case billing, googlePlay, payPal, membershipDocuments }

    static func query(in period: DateInterval, scope: SearchScope = .billing) -> String {
        let bounds = "after:\(Int(period.start.timeIntervalSince1970) - 1) before:\(Int(period.end.timeIntervalSince1970)) -in:sent -in:drafts"
        switch scope {
        case .googlePlay: return "\(bounds) from:googleplay-noreply@google.com"
        case .payPal:
            let senders = PayPalReceipt.senderDomains.sorted().map { "from:\($0)" }.joined(separator: " ")
            return "\(bounds) {\(senders)}"
        case .membershipDocuments:
            return "\(bounds) from:basic-fit {has:attachment subject:welcome subject:bienvenue subject:welkom subject:benvenuto subject:benvenuta subject:contrat subject:contratto subject:contract subject:membership subject:abonnement subject:abbonamento subject:lidmaatschap subject:cancellation subject:résiliation subject:opzegging}"
        case .billing: break
        }
        let terms = """
        subscription subscriptions renewal renews renewed receipt invoice billing trial membership payment \
        abbonamento abbonamenti rinnovo rinnova scadrà ricevuta fattura pagamento \
        abonnement renouvellement facture reçu prélèvement rechnung zahlung verlängerung
        """
        // Gmail's brace operator treats its operands as alternatives.
        let subjects = terms.split(separator: " ").map { "subject:\($0)" }.joined(separator: " ")
        let phrases = ["amount paid", "payment received", "your receipt", "your subscription", "billing period",
                       "next billing date", "renews on", "importo pagato", "periodo di fatturazione",
                       "prossimo addebito", "montant payé", "prochain prélèvement", "rechnungszeitraum"]
        let fullText = (phrases + MailAnalysis.paidPlanExamples).map { "\"\($0)\"" }
        let alternatives = ([subjects, "filename:invoice", "filename:receipt", "filename:fattura", "filename:facture"] + fullText).joined(separator: " ")
        return "\(bounds) {\(alternatives)}"
    }

    func page(in period: DateInterval, scope: SearchScope = .billing, token pageToken: String?) async throws -> Page {
        var query = ["q": Self.query(in: period, scope: scope), "maxResults": "100", "fields": "messages(id),nextPageToken"]
        query["pageToken"] = pageToken
        return try await get(["messages"], query)
    }

    struct Payload: Decodable {
        struct Header: Decodable { let name: String; let value: String }
        struct Body: Decodable { let data: String?; let attachmentId: String?; let size: Int? }
        let mimeType: String
        let filename: String?
        let headers: [Header]?
        let body: Body?
        let parts: [Payload]?

        func header(_ name: String) -> String {
            headers?.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value ?? ""
        }
    }

    struct Message: Decodable {
        let internalDate: String
        let payload: Payload
        let snippet: String?
    }

    private struct MessageContent {
        let membershipPDFs: Bool
        let isGooglePlay: Bool
        var pdfCount = 0
        var sections = [String]()
        var playSKUs = Set<String>()
    }

    func message(_ id: String) async throws -> (BillingMessage, Date) {
        let raw: Message = try await get(["messages", id], ["format": "full"])
        guard let milliseconds = Double(raw.internalDate) else { throw FinderError("Gmail returned a message without its date.") }
        let subject = raw.payload.header("Subject")
        let sender = raw.payload.header("From")
        let membershipPDFs = MailReader.isBasicFitSender(sender) &&
            subject.range(of: "welcom|welkom|bienvenue|benvenut|contrac?t|contratt|membership|abonnement|abbonamento|lidmaatschap", options: [.regularExpression, .caseInsensitive]) != nil
        var parts = MessageContent(membershipPDFs: membershipPDFs, isGooglePlay: PlayReceipt.isPlaySender(sender))
        let text = try await content(of: raw.payload, messageID: id, collected: &parts)
        let fallback = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? (raw.snippet ?? "") : text
        return (BillingMessage(subject: subject, sender: sender,
                               body: fallback, source: "", receiptSections: parts.sections.isEmpty ? nil : parts.sections,
                               playSKU: parts.playSKUs.count == 1 ? parts.playSKUs.first : nil),
                Date(timeIntervalSince1970: milliseconds / 1000))
    }

    private func content(
        of part: Payload, messageID: String, collected: inout MessageContent
    ) async throws -> String {
        try Task.checkCancellation()
        let type = part.mimeType.lowercased()
        if let parts = part.parts, type.hasPrefix("multipart/") {
            if type == "multipart/alternative" {
                var preferred = ""
                for child in parts.sorted(by: { ($0.mimeType == "text/plain" ? 0 : 1) < ($1.mimeType == "text/plain" ? 0 : 1) }) {
                    let text = try await content(
                        of: child, messageID: messageID, collected: &collected
                    )
                    if preferred.isEmpty {
                        preferred = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    } else {
                        // Some senders put a generic link in plain text and the receipt in HTML.
                        let details = text.components(separatedBy: .newlines).filter { line in
                            MailAnalysis.hasReceiptDetail(line) && !preferred.localizedCaseInsensitiveContains(line.trimmingCharacters(in: .whitespaces))
                        }
                        if !details.isEmpty { preferred += "\n" + text }
                    }
                }
                return preferred
            }
            var sections = [String]()
            for child in parts {
                let text = try await content(
                    of: child, messageID: messageID, collected: &collected
                )
                if !text.isEmpty { sections.append(text) }
            }
            return sections.joined(separator: "\n")
        }
        let filename = part.filename ?? ""
        let isPDF = type == "application/pdf" && collected.pdfCount < 3 && (collected.membershipPDFs || MailReader.isBillingDocument(filename))
        guard isPDF || (filename.isEmpty && ["text/plain", "text/html"].contains(type)),
              let body = part.body, (body.size ?? 0) <= 8_000_000 else { return "" }
        let encoded: String?
        if let data = body.data, !data.isEmpty {
            encoded = data
        } else if let attachment = body.attachmentId {
            let item: Payload.Body = try await get(["messages", messageID, "attachments", attachment])
            encoded = item.data
        } else { return "" }
        guard let encoded, let bytes = Self.base64URL(encoded) else { return "" }
        let text: String
        if isPDF {
            collected.pdfCount += 1
            text = MailReader.pdfText(bytes) ?? ""
        } else {
            let decoded = Self.decodeText(bytes, contentType: part.header("Content-Type"))
            if collected.isGooglePlay, let sku = PlayReceipt.productSKU(in: decoded) {
                collected.playSKUs.insert(sku)
            }
            text = type == "text/html" ? Self.renderHTML(decoded) : decoded
        }
        if !text.isEmpty { collected.sections.append(text) }
        return text
    }

    private static func decodeText(_ bytes: Data, contentType: String) -> String {
        let declared = contentType.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        let charset = declared.first { $0.lowercased().hasPrefix("charset=") }.map {
            String($0.dropFirst(8)).trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
        }
        let cf = charset.map { CFStringConvertIANACharSetNameToEncoding($0 as CFString) } ?? kCFStringEncodingInvalidId
        let encoding = cf == kCFStringEncodingInvalidId ? String.Encoding.utf8 :
            String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
        return String(data: bytes, encoding: encoding) ?? String(decoding: bytes, as: UTF8.self)
    }

    private static func renderHTML(_ string: String) -> String {
        // Render text only. Email markup is never loaded in a browser or web view.
        return string.replacingOccurrences(of: #"(?is)<(script|style|head)\b[^>]*>.*?</\1\s*>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)</?(?:br|div|p|tr|li|h[1-6])\b[^>]*>"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: "<[^>]*>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'").replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&euro;", with: "€").replacingOccurrences(of: "&amp;", with: "&")
    }

    static func base64URL(_ value: String) -> Data? {
        let text = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        return Data(base64Encoded: text + String(repeating: "=", count: (4 - text.utf8.count % 4) % 4))
    }

    private func get<T: Decodable>(_ path: [String], _ query: [String: String] = [:]) async throws -> T {
        var url = URL(string: "https://gmail.googleapis.com/gmail/v1/users/me")!
        for segment in path {
            guard !segment.isEmpty, segment.range(of: #"^[a-zA-Z0-9_-]+$"#, options: .regularExpression) != nil
            else { throw FinderError("Gmail returned an invalid resource identifier.") }
            url.append(path: segment)
        }
        url.append(queryItems: query.map { URLQueryItem(name: $0.key, value: $0.value) })
        let operation: String
        let units: Int
        if path.contains("attachments") {
            (operation, units) = ("attachments.get", 20)
        } else if path.count == 2 {
            (operation, units) = ("messages.get", 60)
        } else if path.first == "messages" {
            (operation, units) = ("messages.list", 5)
        } else {
            (operation, units) = ("profile", 1)
        }

        var retries = 0
        var attemptedRefresh = false
        var forceRefresh = false
        while true {
            try Task.checkCancellation()
            try await pacer.wait(units: units)
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
            request.setValue("Bearer " + (try await token(forceRefresh)), forHTTPHeaderField: "Authorization")
            forceRefresh = false
            let (data, response) = try await session.data(for: request)
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            if (200..<300).contains(status) { return try JSONDecoder().decode(T.self, from: data) }
            let failure = GmailAPIError(status: status, data: data)
            Self.log.notice("Gmail \(operation, privacy: .public) returned HTTP \(status), reason \(failure.diagnosticReason, privacy: .public).")
            if status == 401 && !attemptedRefresh {
                attemptedRefresh = true
                forceRefresh = true
                continue
            }
            guard (failure.isRateLimited || (500...599).contains(status)), retries < 7 else { throw failure }
            let serverDelay = Self.retryDelay(http?.value(forHTTPHeaderField: "Retry-After"))
            guard serverDelay <= 120 else { throw failure }
            let seconds = max(serverDelay, (1 << retries) + Int.random(in: 0...1))
            retries += 1
            await onRetry(seconds)
            try await sleepForRetry(seconds)
            try Task.checkCancellation()
            await onRetry(0)
        }
    }

    private static func retryDelay(_ header: String?) -> Int {
        guard let header else { return 0 }
        if let seconds = Int(header) { return max(0, seconds) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .gmt
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let date = formatter.date(from: header) else { return 0 }
        return max(0, Int(ceil(date.timeIntervalSinceNow)))
    }
}
