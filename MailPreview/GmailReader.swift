import Foundation
import CoreFoundation

struct GmailAPIError: LocalizedError {
    let status: Int

    var errorDescription: String? {
        switch status {
        case 401, 403: "Google didn’t allow Gmail access. Reconnect Gmail and grant read-only access."
        case 404: "This message is no longer available in Gmail."
        case 429: "Gmail’s request limit was reached. Try another scan in a few minutes."
        case 500...599: "Gmail is temporarily unavailable. Try another scan in a few minutes."
        default: "Gmail returned an error (HTTP \(status))."
        }
    }
}

struct GmailReader: Sendable {
    let token: @Sendable () async throws -> String
    let session: URLSession

    init(session: URLSession = URLSession(configuration: .ephemeral),
         token: @escaping @Sendable () async throws -> String) {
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

    static func query(in period: DateInterval) -> String {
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
        return "after:\(Int(period.start.timeIntervalSince1970) - 1) before:\(Int(period.end.timeIntervalSince1970)) -in:sent -in:drafts {\(alternatives)}"
    }

    func page(in period: DateInterval, token pageToken: String?) async throws -> Page {
        var query = ["q": Self.query(in: period), "maxResults": "100", "fields": "messages(id),nextPageToken"]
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
    }

    func message(_ id: String) async throws -> (BillingMessage, Date) {
        let raw: Message = try await get(["messages", id], ["format": "full"])
        guard let milliseconds = Double(raw.internalDate) else { throw FinderError("Gmail returned a message without its date.") }
        var pdfCount = 0
        var receiptSections = [String]()
        let text = try await content(of: raw.payload, messageID: id, pdfCount: &pdfCount, receiptSections: &receiptSections)
        return (BillingMessage(subject: raw.payload.header("Subject"), sender: raw.payload.header("From"),
                               body: text, source: "", receiptSections: receiptSections),
                Date(timeIntervalSince1970: milliseconds / 1000))
    }

    private func content(
        of part: Payload, messageID: String, pdfCount: inout Int, receiptSections: inout [String]
    ) async throws -> String {
        try Task.checkCancellation()
        let type = part.mimeType.lowercased()
        if let parts = part.parts, type.hasPrefix("multipart/") {
            if type == "multipart/alternative" {
                var preferred = ""
                for child in parts.sorted(by: { ($0.mimeType == "text/plain" ? 0 : 1) < ($1.mimeType == "text/plain" ? 0 : 1) }) {
                    let text = try await content(
                        of: child, messageID: messageID, pdfCount: &pdfCount, receiptSections: &receiptSections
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
                    of: child, messageID: messageID, pdfCount: &pdfCount, receiptSections: &receiptSections
                )
                if !text.isEmpty { sections.append(text) }
            }
            return sections.joined(separator: "\n")
        }
        let filename = part.filename ?? ""
        let isPDF = type == "application/pdf" && pdfCount < 3 &&
            filename.range(of: "invoice|receipt|fattur|ricevut|factur|reçu|bill|rechnung", options: [.regularExpression, .caseInsensitive]) != nil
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
            pdfCount += 1
            text = MailReader.pdfText(bytes) ?? ""
        } else {
            text = Self.messageText(bytes, contentType: part.header("Content-Type"), isHTML: type == "text/html")
        }
        if !text.isEmpty { receiptSections.append(text) }
        return text
    }

    private static func messageText(_ bytes: Data, contentType: String, isHTML: Bool) -> String {
        let declared = contentType.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        let charset = declared.first { $0.lowercased().hasPrefix("charset=") }.map {
            String($0.dropFirst(8)).trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
        }
        let cf = charset.map { CFStringConvertIANACharSetNameToEncoding($0 as CFString) } ?? kCFStringEncodingInvalidId
        let encoding = cf == kCFStringEncodingInvalidId ? String.Encoding.utf8 :
            String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
        let string = String(data: bytes, encoding: encoding) ?? String(decoding: bytes, as: UTF8.self)
        guard isHTML else { return string }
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
        for attempt in 0...2 {
            try Task.checkCancellation()
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
            request.setValue("Bearer " + (try await token()), forHTTPHeaderField: "Authorization")
            let (data, response) = try await session.data(for: request)
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            if (200..<300).contains(status) { return try JSONDecoder().decode(T.self, from: data) }
            if (status == 429 || (500...599).contains(status)), attempt < 2 {
                let delay = Int(http?.value(forHTTPHeaderField: "Retry-After") ?? "") ?? (1 << attempt)
                guard delay <= 30 else { throw GmailAPIError(status: status) }
                try await Task.sleep(for: .seconds(max(1, delay)))
                continue
            }
            throw GmailAPIError(status: status)
        }
        throw FinderError("Gmail couldn’t finish the request.")
    }
}
