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
        return subject.range(of: terms, options: .regularExpression) != nil
    }
}

struct BillingMessage: Decodable, Sendable {
    let subject: String
    let sender: String
    let body: String
    let source: String
}

enum MailReader {
    private struct Failure: Decodable { let failure: Int }

    static func fetch<T: Decodable & Sendable>(_ args: [String], as: T.Type) async throws -> T {
        guard let script = Bundle.main.url(forResource: "MailAccess", withExtension: "scpt") else {
            throw FinderError("The Mail reader is missing from this build.")
        }
        let result = try await Task.detached(priority: .userInitiated) {
            let data = try execute(script: script, arguments: args)
            if let error = try? JSONDecoder().decode(Failure.self, from: data) {
                throw mailError(error.failure)
            }
            return try JSONDecoder().decode(T.self, from: data)
        }.value
        try Task.checkCancellation()
        return result
    }

    // Mail checks the sending process's entitlements in addition to the user's Automation grant.
    // Run the bundled script inside the signed app, with one language instance per invocation.
    static func execute(script url: URL, arguments: [String]) throws -> Data {
        guard let language = OSALanguage(forName: "AppleScript") else {
            throw FinderError("The AppleScript language is unavailable on this Mac.")
        }
        let instance = OSALanguageInstance(language: language)
        let script = try OSAScript(contentsOf: url, languageInstance: instance, using: [])
        var failure: NSDictionary?
        guard let reply = script.executeHandler(withName: "readmail", arguments: [arguments], error: &failure),
              let text = reply.stringValue else {
            let code = (failure?[OSAScriptErrorNumberKey] as? NSNumber)?.intValue
            throw mailError(code)
        }
        return Data(text.utf8)
    }

    private static func mailError(_ code: Int?) -> FinderError {
        switch code {
        case -1743:
            FinderError("macOS denied Mail access. In System Settings → Privacy & Security → Automation, allow Obolo Mail Preview to access Mail, then try again.")
        case -10004:
            FinderError("Mail rejected the preview’s account request (−10004). The app’s Mail integration needs attention. Changing your Automation setting won’t fix this error.")
        case -27010:
            FinderError("Apple Mail’s message list changed while it was syncing. Let Mail finish syncing, then start a new scan.")
        case -1712:
            FinderError("Mail took too long to respond. Finish any setup in Apple Mail, then try again.")
        case -1728:
            FinderError("The account, inbox, or message is unavailable. Check that the account is enabled in Apple Mail.")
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
                  headers.range(of: "invoice|receipt|fattur|ricevut|factur|reçu|bill|rechnung", options: .regularExpression) != nil,
                  let bytes = Data(base64Encoded: String(piece[gap.upperBound...]), options: .ignoreUnknownCharacters),
                  let pdf = PDFDocument(data: bytes), !pdf.isLocked else { continue }
            let text = (0..<min(3, pdf.pageCount)).compactMap { pdf.page(at: $0)?.string }.joined(separator: "\n")
            if !text.isEmpty { texts.append(String(text.prefix(12_000))) }
        }
        return texts
    }
}

struct FinderError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
