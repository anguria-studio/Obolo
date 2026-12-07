import Foundation
import OSAKit
import PDFKit
import Synchronization

/// Process-wide cache of compiled `NSRegularExpression` instances so multi-language patterns
/// compile once instead of on every line of every message.
enum MailRegex {
    private struct Key: Hashable {
        let pattern: String
        let options: UInt
    }

    private static let cache = Mutex<[Key: NSRegularExpression]>([:])

    static func compiled(_ pattern: String, options: NSRegularExpression.Options = []) -> NSRegularExpression? {
        let key = Key(pattern: pattern, options: options.rawValue)
        if let existing = cache.withLock({ $0[key] }) { return existing }
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return nil }
        cache.withLock { store in
            // Bound growth from occasional dynamic patterns while keeping all static patterns hot.
            if store.count < 512 { store[key] = regex }
        }
        return regex
    }

    static func contains(_ pattern: String, in text: String, options: NSRegularExpression.Options = []) -> Bool {
        range(of: pattern, in: text, options: options) != nil
    }

    static func range(of pattern: String, in text: String, options: NSRegularExpression.Options = [],
                      in subrange: Range<String.Index>? = nil) -> Range<String.Index>? {
        guard let regex = compiled(pattern, options: options) else { return nil }
        let searchRange = subrange ?? text.startIndex..<text.endIndex
        let nsRange = NSRange(searchRange, in: text)
        guard let match = regex.firstMatch(in: text, range: nsRange) else { return nil }
        return Range(match.range, in: text)
    }

    static func replacing(_ pattern: String, in text: String, with template: String,
                          options: NSRegularExpression.Options = []) -> String {
        guard let regex = compiled(pattern, options: options) else { return text }
        return regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }

    static func firstMatch(_ pattern: String, in text: String, options: NSRegularExpression.Options = []) -> [String]? {
        guard let regex = compiled(pattern, options: options),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (0..<match.numberOfRanges).map { index in
            Range(match.range(at: index), in: text).map { String(text[$0]) } ?? ""
        }
    }

    static func matches(_ pattern: String, in text: String, options: NSRegularExpression.Options = []) -> [[String]] {
        guard let regex = compiled(pattern, options: options) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { match in
            (0..<match.numberOfRanges).map { index in
                Range(match.range(at: index), in: text).map { String(text[$0]) } ?? ""
            }
        }
    }

    static func rangedMatches(_ pattern: String, in text: String,
                              options: NSRegularExpression.Options = []) -> [(range: Range<String.Index>, groups: [String])] {
        guard let regex = compiled(pattern, options: options) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let range = Range(match.range, in: text) else { return nil }
            return (range, (0..<match.numberOfRanges).map { index in
                Range(match.range(at: index), in: text).map { String(text[$0]) } ?? ""
            })
        }
    }
}

extension String {
    func regexRange(_ pattern: String, options: NSRegularExpression.Options = [],
                    range subrange: Range<String.Index>? = nil) -> Range<String.Index>? {
        MailRegex.range(of: pattern, in: self, options: options, in: subrange)
    }

    func matchesRegex(_ pattern: String, options: NSRegularExpression.Options = []) -> Bool {
        MailRegex.contains(pattern, in: self, options: options)
    }

    func replacingRegex(_ pattern: String, with template: String, options: NSRegularExpression.Options = []) -> String {
        MailRegex.replacing(pattern, in: self, with: template, options: options)
    }
}

extension Substring {
    func regexRange(_ pattern: String, options: NSRegularExpression.Options = []) -> Range<String.Index>? {
        MailRegex.range(of: pattern, in: base, options: options, in: startIndex..<endIndex)
    }

    func matchesRegex(_ pattern: String, options: NSRegularExpression.Options = []) -> Bool {
        regexRange(pattern, options: options) != nil
    }
}

/// Decodes common HTML named and numeric character entities so European accented words,
/// punctuation and currency symbols match regexes and render cleanly in excerpts.
enum MailHTML {
    private static let namedEntities: [String: String] = [
        "nbsp": " ", "ensp": " ", "emsp": " ", "thinsp": " ",
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'",
        "euro": "€", "pound": "£", "yen": "¥", "cent": "¢", "curren": "¤",
        "copy": "©", "reg": "®", "trade": "™", "sect": "§", "deg": "°", "ordm": "º", "ordf": "ª",
        "ndash": "–", "mdash": "—", "minus": "−", "times": "×", "divide": "÷", "plusmn": "±",
        "lsquo": "‘", "rsquo": "’", "sbquo": "‚", "ldquo": "“", "rdquo": "”", "bdquo": "„",
        "laquo": "«", "raquo": "»", "lsaquo": "‹", "rsaquo": "›",
        "bull": "•", "middot": "·", "hellip": "…", "lowast": "*", "iexcl": "¡", "iquest": "¿",
        "agrave": "à", "aacute": "á", "acirc": "â", "atilde": "ã", "auml": "ä", "aring": "å", "aelig": "æ",
        "Agrave": "À", "Aacute": "Á", "Acirc": "Â", "Atilde": "Ã", "Auml": "Ä", "Aring": "Å", "AElig": "Æ",
        "ccedil": "ç", "Ccedil": "Ç",
        "egrave": "è", "eacute": "é", "ecirc": "ê", "euml": "ë",
        "Egrave": "È", "Eacute": "É", "Ecirc": "Ê", "Euml": "Ë",
        "igrave": "ì", "iacute": "í", "icirc": "î", "iuml": "ï",
        "Igrave": "Ì", "Iacute": "Í", "Icirc": "Î", "Iuml": "Ï",
        "ntilde": "ñ", "Ntilde": "Ñ",
        "ograve": "ò", "oacute": "ó", "ocirc": "ô", "otilde": "õ", "ouml": "ö", "oslash": "ø", "oelig": "œ",
        "Ograve": "Ò", "Oacute": "Ó", "Ocirc": "Ô", "Otilde": "Õ", "Ouml": "Ö", "Oslash": "Ø", "OElig": "Œ",
        "ugrave": "ù", "uacute": "ú", "ucirc": "û", "uuml": "ü",
        "Ugrave": "Ù", "Uacute": "Ú", "Ucirc": "Û", "Uuml": "Ü",
        "yacute": "ý", "yuml": "ÿ", "Yacute": "Ý", "Yuml": "Ÿ",
        "szlig": "ß",
    ]

    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        guard let regex = MailRegex.compiled(#"&(?:#x([0-9A-Fa-f]{1,6})|#([0-9]{1,7})|([A-Za-z][A-Za-z0-9]{1,15}));"#) else { return text }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }
        var out = ""
        out.reserveCapacity(text.utf8.count)
        var cursor = 0
        for match in matches {
            if match.range.location > cursor {
                out += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            }
            var replacement: String?
            if match.range(at: 1).location != NSNotFound {
                let hex = ns.substring(with: match.range(at: 1))
                if let code = UInt32(hex, radix: 16), let scalar = UnicodeScalar(code) {
                    replacement = code == 160 ? " " : String(scalar)
                }
            } else if match.range(at: 2).location != NSNotFound {
                let dec = ns.substring(with: match.range(at: 2))
                if let code = UInt32(dec, radix: 10), let scalar = UnicodeScalar(code) {
                    replacement = code == 160 ? " " : String(scalar)
                }
            } else if match.range(at: 3).location != NSNotFound {
                let name = ns.substring(with: match.range(at: 3))
                replacement = namedEntities[name] ?? namedEntities[name.lowercased()]
            }
            out += replacement ?? ns.substring(with: match.range)
            cursor = match.range.location + match.range.length
        }
        if cursor < ns.length {
            out += ns.substring(with: NSRange(location: cursor, length: ns.length - cursor))
        }
        return out
    }
}

struct MailAccount: Decodable, Hashable, Identifiable {
    let id: String
    let name: String
    let address: String
    /// The account holder's name as set in Mail. Optional so an older reader script still decodes.
    var fullName: String? = nil
}

struct MailHeader: Decodable, Identifiable {
    let id: String
    let subject: String
    let identity: String
    let age: Double
    /// From header. Optional so an older reader script still decodes.
    var sender: String? = nil

    var isBilling: Bool { Self.isBillingSubject(subject) }

    static func isBillingSubject(_ subject: String) -> Bool {
        let folded = subject.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .replacingOccurrences(of: "ß", with: "ss")
        let terms = #"\b(?:subscri\w*|renew\w*|receipt\w*|invoice\w*|billing|bill|membership\w*|trial|payment\w*|charge\w*|cancel\w*|expir\w*|refund\w*|mandate|direct debit|sepa|welcome|price (?:change|increase|update)|abbonament\w*|rinnov\w*|ricevut\w*|fattur\w*|bollett\w*|polizz\w*|pagament\w*|addebit\w*|scadenz\w*|disdett\w*|annullat\w*|rimbors\w*|benvenut\w*|iscrizion\w*|contratto|abonnement\w*|renouvel\w*|factur\w*|recu|paiement\w*|prelevement\w*|echeanc\w*|resili\w*|rembours\w*|bienvenue|forfait|adhesion|zahlung\w*|rechnung\w*|quittung|verlanger\w*|kundigung|gekundigt|lastschrift\w*|mitgliedschaft\w*|erstattung|abbuchung|willkommen|abo|suscripcion\w*|renovacion|recibo\w*|factura\w*|pago\w*|cobro\w*|vencimiento|cancelacion|reembolso|domiciliacion|bienvenid\w*|factuur|facturen|betaling\w*|verleng\w*|opzeg\w*|lidmaatschap|incasso|terugbetaling|vervaldatum|welkom|fatura\w*|assinatura\w*|renovacao|cobranca|cancelamento|estorno|debito direto|bem-vind\w*)\b"#
        let phrases = #"\b(?:contratto di abbonamento|contrat d['’]adhesion|automatic payments?|pagamento automatico|paiement automatique|automatische zahlung\w*|pago automatico|automatische betaling\w*|pagamento automatico|payment (?:failed|declined)|new price|nuovo prezzo|nouveau (?:prix|tarif)|neuer preis|nuevo precio|nieuwe prijs|novo preco)\b"#
        return MailRegex.contains(terms, in: folded) || MailRegex.contains(phrases, in: folded)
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
    /// PDFs whose text was read, and the characters it gave. Nil when the reader does not count them.
    var pdfCount: Int? = nil
    var pdfCharacters: Int? = nil
    /// Text of the billing PDFs, for a reader with no raw source to find them in (IMAP fetches
    /// parts). Nil: extraction reads the PDFs from `source`.
    var pdfTexts: [String]? = nil
    /// The To header, for a reader with no raw source. Nil: extraction reads it from `source`.
    var recipient: String? = nil
}

enum MailSourceLink {
    private static let dotAtom = #"[A-Za-z0-9!#$%&'*+/=?^_`{|}~-]+(?:\.[A-Za-z0-9!#$%&'*+/=?^_`{|}~-]+)*"#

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

    /// Billing PDFs usually arrive as base64 MIME parts of a message's source. Read text from the first
    /// three pages of matching documents entirely in memory. Scanned PDFs have no text layer.
    static func invoiceText(in raw: String) -> [String] {
        guard !raw.isEmpty else { return [] }
        let mime = raw.replacingOccurrences(of: "\r\n", with: "\n")
        var texts = [String]()
        let pieces = mime.components(separatedBy: "\n--")
        for piece in pieces where texts.count < 3 {
            guard let gap = piece.range(of: "\n\n") else { continue }
            let headers = String(piece[..<gap.lowerBound]).lowercased()
            // A declared PDF type, or a .pdf name under a generic type such as application/octet-stream.
            let declaredPDF = pdfTypes.contains { headers.contains($0) }
            guard declaredPDF || headers.range(of: #"name\*?\s*=\s*"?[^"\n;]*\.pdf\b"#, options: .regularExpression) != nil,
                  headers.contains("base64"),
                  isBillingDocument(headers),
                  let bytes = Data(base64Encoded: String(piece[gap.upperBound...]), options: .ignoreUnknownCharacters),
                  declaredPDF || looksLikePDF(bytes),
                  let text = pdfText(bytes) else { continue }
            texts.append(text)
        }
        return texts
    }

    static func isBillingDocument(_ name: String) -> Bool {
        MailRegex.contains("invoice|receipt|fattur|ricevut|factur|reçu|bill|rechnung|contrac?t|contratt|vereinbarung|overeenkomst|lidmaatschap|membership|abbonament|abonnement|fatura|factuur|recibo|quittung|vertrag|mitgliedschaft|mandat",
                           in: name, options: .caseInsensitive)
    }

    static let pdfTypes = ["application/pdf", "application/x-pdf"]

    /// A file name ending in .pdf, in any case.
    static func hasPDFName(_ filename: String) -> Bool {
        filename.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasSuffix(".pdf")
    }

    /// The `%PDF` signature within the first kilobyte, where readers accept it.
    static func looksLikePDF(_ bytes: Data) -> Bool {
        bytes.prefix(1024).range(of: Data("%PDF".utf8)) != nil
    }

    static func pdfText(_ bytes: Data) -> String? {
        guard let pdf = PDFDocument(data: bytes), !pdf.isLocked else { return nil }
        let pageLimit = min(3, pdf.pageCount)
        let pages = (0..<pageLimit).map { pdf.page(at: $0)?.string ?? "" }
        if DocumentOCR.hasUsableText(pages) {
            let text = pages.joined(separator: "\n")
            return text.isEmpty ? nil : String(text.prefix(12_000))
        }
        // Fallback to Vision OCR only when PDFKit extracts no usable text (scanned PDF attachment).
        let ocrPages = DocumentOCR.recognizePDF(bytes, pages: 0..<pageLimit, maxCharacters: 12_000).map(\.text)
        guard DocumentOCR.hasUsableText(ocrPages) else { return nil }
        let ocrText = ocrPages.joined(separator: "\n")
        return ocrText.isEmpty ? nil : String(ocrText.prefix(12_000))
    }
}

struct FinderError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
