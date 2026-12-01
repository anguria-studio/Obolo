import Foundation
import OSAKit
import PDFKit

struct MailAccount: Decodable, Hashable, Identifiable {
    let id: String
    let name: String
    let address: String
}

struct MailHeader: Decodable, Identifiable {
    let id: String
    let subject: String
    let identity: String
    let age: Double

    var isBilling: Bool {
        let terms = #"(?i)\b(subscription|renew|receipt|invoice|billing|membership|trial|payment|abbonament|rinnov|ricevut|fattur|pagament|abonnement|renouvel|factur|reçu|prélèvement|zahlung|rechnung|abo\b)\w*"#
        let membershipOrPayment = #"(?i)\b(?:basic[- ]fit|contratto di abbonamento|contrat d['’]adhésion|lidmaatschap|automatic payments?|pagamento automatico|paiement automatique)\b"#
        return subject.range(of: terms, options: .regularExpression) != nil ||
            subject.range(of: membershipOrPayment, options: .regularExpression) != nil
    }
}

struct BillingMessage: Decodable, Sendable {
    let subject: String
    let sender: String
    let body: String
    let source: String
    // Gmail supplies its MIME sections separately. Apple Mail supplies the body and source.
    var receiptSections: [String]? = nil
    var internetMessageID: String? = nil
    var playSKU: String? = nil
}

enum MailSourceLink {
    private static let dotAtom = #"[A-Za-z0-9!#$%&'*+/=?^_`{|}~-]+(?:\.[A-Za-z0-9!#$%&'*+/=?^_`{|}~-]+)*"#

    static func gmail(messageID: String, account: String?) -> URL? {
        guard let account, account.range(of: #"\A\#(dotAtom)@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+\z"#,
                                         options: .regularExpression) != nil,
              messageID.range(of: #"\A[A-Za-z0-9_-]{1,128}\z"#, options: .regularExpression) != nil,
              let encodedAccount = account.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else { return nil }
        var link = URLComponents()
        link.scheme = "https"
        link.host = "mail.google.com"
        link.path = "/mail/u/"
        link.percentEncodedQuery = "authuser=\(encodedAccount)"
        link.fragment = "all/\(messageID)"
        return link.url
    }

    static func appleMail(messageID: String?, discoveredID: String) -> URL? {
        guard let messageID, let fetched = rfcMessageID(messageID) else { return nil }
        if !discoveredID.isEmpty, rfcMessageID(discoveredID) != fetched { return nil }
        let safeCharacters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~@")
        guard let encoded = fetched.addingPercentEncoding(withAllowedCharacters: safeCharacters) else { return nil }
        return URL(string: "message://%3C\(encoded)%3E")
    }

    private static func rfcMessageID(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        let bare = trimmed.hasPrefix("<") && trimmed.hasSuffix(">") ?
            String(trimmed.dropFirst().dropLast()) : trimmed
        let pattern = #"\A\#(dotAtom)@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\z"#
        guard bare.utf8.count <= 998, bare.range(of: pattern, options: .regularExpression) != nil else { return nil }
        return bare
    }
}

actor MailReader {
    private struct Failure: Decodable { let failure: Int }
    private let scriptURL: URL?
    private var loaded: OSAScript?

    init(scriptURL: URL? = Bundle.main.url(forResource: "MailAccess", withExtension: "scpt")) {
        self.scriptURL = scriptURL
    }

    func fetch<T: Decodable & Sendable>(_ args: [String], as: T.Type) throws -> T {
        try Task.checkCancellation()
        let data = try execute(args)
        try Task.checkCancellation()
        if let failure = try? JSONDecoder().decode(Failure.self, from: data) {
            throw Self.mailError(failure.failure, operation: args.first)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    // One serialized script instance retains folder references from discovery through
    // analysis and sends events under the signed application's Automation permission.
    func execute(_ arguments: [String]) throws -> Data {
        guard let scriptURL else { throw FinderError("The Mail reader is missing from this build.") }
        if loaded == nil {
            guard let language = OSALanguage(forName: "AppleScript") else {
                throw FinderError("The AppleScript language is unavailable on this Mac.")
            }
            loaded = try OSAScript(contentsOf: scriptURL, languageInstance: OSALanguageInstance(language: language), using: [])
        }
        var failure: NSDictionary?
        guard let reply = loaded?.executeHandler(withName: "readmail", arguments: [arguments], error: &failure),
              let text = reply.stringValue else {
            let code = (failure?[OSAScriptErrorNumberKey] as? NSNumber)?.intValue
            throw Self.mailError(code, operation: arguments.first)
        }
        return Data(text.utf8)
    }

    private static func mailError(_ code: Int?, operation: String?) -> FinderError {
        switch code {
        case -1743:
            FinderError("macOS denied Mail access. In System Settings → Privacy & Security → Automation, allow this preview to access Mail, then try again.")
        case -10004:
            FinderError("Mail rejected the preview’s account request (−10004). The app’s Mail integration needs attention. Changing your Automation setting won’t fix this error.")
        case -27010:
            FinderError("Apple Mail’s message list changed while it was syncing. Let Mail finish syncing, then start a new scan.")
        case -1712:
            FinderError("Mail took too long to respond. Finish any setup in Apple Mail, then try again.")
        case -1728 where operation == "mailboxes" || operation == "checkFolders":
            FinderError("Apple Mail couldn’t open the folder list for this account (−1728). Refresh the folder list to try again.")
        case -1728, -27011:
            FinderError("Apple Mail could no longer locate this folder or message. Refresh the folder list and try again.")
        case let code?:
            FinderError("Apple Mail returned error \(code). Open Mail and try again.")
        case nil:
            FinderError("The preview could not read Apple Mail’s response. Open Mail and try again.")
        }
    }

    /// Gmail billing PDFs usually arrive as base64 MIME parts. Read text from the first
    /// three pages of matching documents entirely in memory. Scanned PDFs have no text layer.
    static func invoiceText(in raw: String) -> [String] {
        guard !raw.isEmpty else { return [] }
        let mime = raw.replacingOccurrences(of: "\r\n", with: "\n")
        var texts = [String]()
        let pieces = mime.components(separatedBy: "\n--")
        for piece in pieces where texts.count < 3 {
            guard let gap = piece.range(of: "\n\n") else { continue }
            let headers = String(piece[..<gap.lowerBound]).lowercased()
            guard headers.contains("application/pdf"),
                  headers.contains("base64"),
                  isBillingDocument(headers),
                  let bytes = Data(base64Encoded: String(piece[gap.upperBound...]), options: .ignoreUnknownCharacters),
                  let text = pdfText(bytes) else { continue }
            texts.append(text)
        }
        return texts
    }

    static func isBillingDocument(_ name: String) -> Bool {
        name.range(of: "invoice|receipt|fattur|ricevut|factur|reçu|bill|rechnung|contrac?t|contratt|vereinbarung|overeenkomst|lidmaatschap|membership|abbonament|abonnement",
                   options: [.caseInsensitive, .regularExpression]) != nil
    }

    static func isBasicFitSender(_ sender: String) -> Bool {
        let address = sender.trimmingCharacters(in: .whitespacesAndNewlines)
        return address.range(of: #"(?i)^(?:[^<>]*<)?[^@<>\s]+@(?:[a-z0-9-]+\.)*basic-fit\.(?:com|nl|be|fr|lu|es|de)(?:>)?$"#,
                             options: .regularExpression) != nil
    }

    static func pdfText(_ bytes: Data) -> String? {
        guard let pdf = PDFDocument(data: bytes), !pdf.isLocked else { return nil }
        let text = (0..<min(3, pdf.pageCount)).compactMap { pdf.page(at: $0)?.string }.joined(separator: "\n")
        return text.isEmpty ? nil : String(text.prefix(12_000))
    }
}

struct FinderError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
