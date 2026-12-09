import Foundation

/// Turns the raw parts an IMAP server returns into text: transfer encodings, charsets, RFC 2047
/// encoded words, RFC 2231 parameters and HTML. No networking: `IMAPMailReader` fetches the bytes,
/// this decides which parts to fetch and what they say.
enum EmailMIME {
    // MARK: Parts

    /// One node of a message's MIME structure, as BODYSTRUCTURE describes it.
    struct Part: Sendable, Equatable {
        /// IMAP section numbers ("1.2" is [1, 2]). The top part of a single-part message is [1].
        var section: [Int]
        /// Lowercased, such as "text" and "html".
        var type: String
        var subtype: String
        /// Content-Type parameters, keys lowercased, values as sent.
        var parameters: [String: String] = [:]
        /// Lowercased Content-Transfer-Encoding, nil when absent.
        var encoding: String? = nil
        /// Octets as transferred (before decoding).
        var size: Int = 0
        /// Lowercased Content-Disposition kind ("attachment", "inline"), nil when absent.
        var disposition: String? = nil
        var dispositionParameters: [String: String] = [:]
        var contentDescription: String? = nil
        /// Parts of a multipart, or the body of an attached message.
        var children: [Part] = []

        var sectionText: String { section.map(String.init).joined(separator: ".") }
        var isMultipart: Bool { type == "multipart" }
        var isMessage: Bool { type == "message" && (subtype == "rfc822" || subtype == "global") }

        /// The attachment's file name: Content-Disposition `filename`, else Content-Type `name`,
        /// RFC 2231 and RFC 2047 encodings decoded.
        var filename: String? {
            EmailMIME.parameter("filename", in: dispositionParameters) ?? EmailMIME.parameter("name", in: parameters)
        }

        var charset: String? { EmailMIME.parameter("charset", in: parameters) }
    }

    /// Which parts of a message to download.
    struct Plan: Sendable, Equatable {
        /// text/plain and text/html parts that are part of the message itself, not attached files.
        var texts: [Part] = []
        /// PDFs to read, at most `maxPDFs`.
        var pdfs: [Part] = []
        /// PDFs left out because they were larger than `maxPDFBytes`.
        var oversizedPDFs = 0
    }

    /// Larger text parts are read only up to this many octets (a partial fetch).
    static let maxTextBytes = 1_000_000
    /// Larger PDFs are not downloaded. The size is the transferred (encoded) size.
    static let maxPDFBytes = 8_000_000
    /// As for Apple Mail (`MailReader.invoiceText`).
    static let maxPDFs = 3
    /// A message with more text parts than this is a digest or a list, not a receipt.
    static let maxTextParts = 8
    /// Maximum MIME nesting depth traversed in `plan` and `displayText`.
    static let maxPartDepth = 32

    /// The text parts of the message and its billing PDFs (any PDF with `readAllPDFs`), in order.
    static func plan(_ root: Part, readAllPDFs: Bool) -> Plan {
        var plan = Plan()
        func visit(_ part: Part, depth: Int) {
            if part.isMultipart || part.isMessage {
                guard depth < maxPartDepth else { return }
                for child in part.children { visit(child, depth: depth + 1) }
                return
            }
            if isPDF(part) {
                let name = [part.filename, part.contentDescription].compactMap { $0 }.joined(separator: " ")
                guard readAllPDFs || MailReader.isBillingDocument(name), plan.pdfs.count < maxPDFs else { return }
                if part.size > maxPDFBytes { plan.oversizedPDFs += 1 } else { plan.pdfs.append(part) }
                return
            }
            if isBodyText(part), plan.texts.count < maxTextParts { plan.texts.append(part) }
        }
        visit(root, depth: 0)
        return plan
    }

    /// Plain or HTML text shown as the message, not a file attached to it.
    static func isBodyText(_ part: Part) -> Bool {
        guard part.type == "text", part.subtype == "plain" || part.subtype == "html" else { return false }
        if part.disposition == "attachment" { return false }
        // A named text part under no disposition is usually an attached file ("notes.txt").
        return part.disposition == "inline" || part.filename == nil
    }

    /// A declared PDF type, or a .pdf name under a generic type such as application/octet-stream.
    static func isPDF(_ part: Part) -> Bool {
        let type = "\(part.type)/\(part.subtype)"
        if MailReader.pdfTypes.contains(type) { return true }
        guard part.type == "application", let name = part.filename else { return false }
        return MailReader.hasPDFName(name)
    }

    static func isDeclaredPDF(_ part: Part) -> Bool {
        MailReader.pdfTypes.contains("\(part.type)/\(part.subtype)")
    }

    // MARK: Message

    /// The message as extraction reads it. `texts` maps a section ("1.2") to its raw,
    /// still transfer-encoded bytes; `pdfs` likewise. Sections missing from the maps are skipped.
    static func message(structure: Part, plan: Plan, texts: [String: Data], pdfs: [String: Data],
                        subject: String, sender: String, recipient: String?, messageID: String?) -> BillingMessage {
        let isPlay = PlayReceipt.isPlaySender(sender)
        var decoded = [String: String]()
        var sections = [String]()
        var skus = Set<String>()
        for part in plan.texts {
            guard let raw = texts[part.sectionText] else { continue }
            let source = text(decodeTransfer(raw, encoding: part.encoding), charset: part.charset)
            if isPlay, let sku = PlayReceipt.productSKU(in: source) { skus.insert(sku) }
            let readable = part.subtype == "html" ? htmlText(source) : plainText(source)
            decoded[part.sectionText] = readable
            if !readable.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { sections.append(readable) }
        }
        var pdfTexts = [String]()
        var pdfCount = 0
        for part in plan.pdfs {
            guard let raw = pdfs[part.sectionText] else { continue }
            let bytes = decodeTransfer(raw, encoding: part.encoding)
            guard isDeclaredPDF(part) || MailReader.looksLikePDF(bytes) else { continue }
            pdfCount += 1
            if let extracted = MailReader.pdfText(bytes) { pdfTexts.append(extracted) }
        }
        let body = displayText(structure, decoded).trimmingCharacters(in: .whitespacesAndNewlines)
        var message = BillingMessage(subject: subject, sender: sender, body: body, source: "",
                                     receiptSections: sections.isEmpty ? nil : sections,
                                     internetMessageID: messageID,
                                     playSKU: skus.count == 1 ? skus.first : nil,
                                     pdfCount: pdfCount, pdfCharacters: pdfTexts.reduce(0) { $0 + $1.count })
        message.pdfTexts = pdfTexts
        message.recipient = recipient.flatMap { $0.isEmpty ? nil : $0 }
        return message
    }

    /// The text a mail app shows: of alternatives the last one read (the richest), of any
    /// other multipart every part in order.
    static func displayText(_ part: Part, _ decoded: [String: String], depth: Int = 0) -> String {
        if part.isMultipart && part.subtype == "alternative" {
            guard depth < maxPartDepth else { return "" }
            for child in part.children.reversed() {
                let text = displayText(child, decoded, depth: depth + 1)
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return text }
            }
            return ""
        }
        if part.isMultipart || part.isMessage {
            guard depth < maxPartDepth else { return "" }
            return part.children.map { displayText($0, decoded, depth: depth + 1) }
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .joined(separator: "\n")
        }
        return decoded[part.sectionText] ?? ""
    }

    // MARK: Transfer encodings

    static func decodeTransfer(_ data: Data, encoding: String?) -> Data {
        switch encoding?.trimmingCharacters(in: .whitespaces).lowercased() {
        case "base64": decodeBase64(data)
        case "quoted-printable": decodeQuotedPrintable(data)
        default: data
        }
    }

    /// Ignores line breaks and anything outside the alphabet; stops at `=` padding (RFC 2045 §6.8)
    /// so trailing footers are not decoded, and tolerates missing padding.
    static func decodeBase64(_ data: Data) -> Data {
        var kept = Data()
        kept.reserveCapacity(data.count)
        for byte in data {
            switch byte {
            case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"),
                 UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "+"), UInt8(ascii: "/"):
                kept.append(byte)
            case UInt8(ascii: "-"): kept.append(UInt8(ascii: "+"))
            case UInt8(ascii: "_"): kept.append(UInt8(ascii: "/"))
            case UInt8(ascii: "="): break
            default: continue
            }
            if byte == UInt8(ascii: "=") { break }
        }
        if kept.count % 4 == 1 { kept.removeLast() }
        while kept.count % 4 != 0 { kept.append(UInt8(ascii: "=")) }
        return Data(base64Encoded: kept) ?? Data()
    }

    static func decodeQuotedPrintable(_ data: Data, underscoreIsSpace: Bool = false) -> Data {
        let bytes = [UInt8](data)
        var out = [UInt8]()
        out.reserveCapacity(bytes.count)
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            if byte == UInt8(ascii: "="), index + 1 < bytes.count {
                // Soft line break: "=" before CRLF or LF, maybe after trailing blanks.
                var after = index + 1
                while after < bytes.count, bytes[after] == UInt8(ascii: " ") || bytes[after] == UInt8(ascii: "\t") { after += 1 }
                if after < bytes.count, bytes[after] == UInt8(ascii: "\n") { index = after + 1; continue }
                if after + 1 < bytes.count, bytes[after] == UInt8(ascii: "\r"), bytes[after + 1] == UInt8(ascii: "\n") {
                    index = after + 2
                    continue
                }
                if index + 2 < bytes.count, let high = hexValue(bytes[index + 1]), let low = hexValue(bytes[index + 2]) {
                    out.append(high << 4 | low)
                    index += 3
                    continue
                }
            } else if byte == UInt8(ascii: "="), index + 1 == bytes.count {
                break
            }
            out.append(underscoreIsSpace && byte == UInt8(ascii: "_") ? UInt8(ascii: " ") : byte)
            index += 1
        }
        return Data(out)
    }

    private static func hexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): byte - UInt8(ascii: "0")
        case UInt8(ascii: "A")...UInt8(ascii: "F"): byte - UInt8(ascii: "A") + 10
        case UInt8(ascii: "a")...UInt8(ascii: "f"): byte - UInt8(ascii: "a") + 10
        default: nil
        }
    }

    // MARK: Charsets

    /// Text in the declared charset. Undeclared or unknown: UTF-8 when the bytes are valid UTF-8,
    /// else Windows-1252, which every byte decodes in. ISO-8859-1 is read as Windows-1252, its
    /// superset, as mail software writes it; ASCII as UTF-8, which mislabelled mail often is.
    static func text(_ data: Data, charset: String?) -> String {
        let name = charset?.trimmingCharacters(in: CharacterSet(charactersIn: "\"' \t\r\n")).lowercased() ?? ""
        switch name {
        case "utf-8", "utf8":
            return String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        case "", "us-ascii", "ascii", "ansi_x3.4-1968", "unknown-8bit", "x-unknown":
            return undeclared(data)
        case "iso-8859-1", "iso8859-1", "latin1", "latin-1", "l1", "cp1252", "windows-1252", "x-cp1252":
            return windows1252(data)
        default:
            var cf = CFStringConvertIANACharSetNameToEncoding(name as CFString)
            if cf == kCFStringEncodingInvalidId, name.hasSuffix("-i") || name.hasSuffix("-e") {
                cf = CFStringConvertIANACharSetNameToEncoding(String(name.dropLast(2)) as CFString)
            }
            if cf != kCFStringEncodingInvalidId {
                let ns = CFStringConvertEncodingToNSStringEncoding(cf)
                if ns != UInt(kCFStringEncodingInvalidId),
                   let decoded = String(data: data, encoding: String.Encoding(rawValue: ns)) {
                    return decoded
                }
            }
            return undeclared(data)
        }
    }

    private static func undeclared(_ data: Data) -> String {
        String(data: data, encoding: .utf8) ?? windows1252(data)
    }

    private static func windows1252(_ data: Data) -> String {
        String(data: data, encoding: .windowsCP1252) ?? String(data: data, encoding: .isoLatin1) ?? ""
    }

    /// Header bytes as sent: UTF-8 when valid (RFC 6532), else Windows-1252.
    static func headerString(_ bytes: [UInt8]) -> String {
        undeclared(Data(bytes))
    }

    // MARK: Headers

    /// Unfolds the value and decodes RFC 2047 encoded words. Adjacent words in one charset are
    /// joined before decoding, so a character split across two words survives.
    static func decodeHeader(_ value: String) -> String {
        let unfolded = value.replacingOccurrences(of: "\r\n", with: "").replacingOccurrences(of: "\n", with: "")
        guard unfolded.contains("=?") else { return unfolded }
        let matches = MailRegex.rangedMatches(#"=\?([^?\s]+)\?([bBqQ])\?([^?\s]*)\?="#, in: unfolded)
        guard !matches.isEmpty else { return unfolded }
        var out = ""
        var pending: (charset: String, bytes: Data)?
        var cursor = unfolded.startIndex
        var afterWord = false
        func flush() {
            if let current = pending { out += text(current.bytes, charset: current.charset) }
            pending = nil
        }
        for match in matches {
            let gap = unfolded[cursor..<match.range.lowerBound]
            // Whitespace between two encoded words is not part of the text.
            let joins = afterWord && gap.allSatisfy(\.isWhitespace)
            let charset = String(match.groups[1].split(separator: "*").first ?? "").lowercased()
            let payload = Data(match.groups[3].utf8)
            let bytes = match.groups[2].lowercased() == "b" ? decodeBase64(payload)
                : decodeQuotedPrintable(payload, underscoreIsSpace: true)
            if joins, let current = pending, current.charset == charset {
                pending = (charset, current.bytes + bytes)
            } else {
                flush()
                if !joins { out += gap }
                pending = (charset, bytes)
            }
            afterWord = true
            cursor = match.range.upperBound
        }
        flush()
        out += unfolded[cursor...]
        return out
    }

    /// An RFC 2231 parameter (`name*`, or `name*0*`, `name*1`… continuations, with
    /// `charset'language'` and percent-encoding), else the plain parameter with any RFC 2047
    /// words decoded. Keys are compared without case.
    static func parameter(_ name: String, in parameters: [String: String]) -> String? {
        let key = name.lowercased()
        var lowered = [String: String]()
        for (k, v) in parameters { lowered[k.lowercased()] = v }
        if let extended = lowered[key + "*"], let value = decode2231(segments: [(extended, true)]) {
            return value
        }
        var segments = [(String, Bool)]()
        var index = 0
        while true {
            if let encoded = lowered["\(key)*\(index)*"] {
                segments.append((encoded, true))
            } else if let plain = lowered["\(key)*\(index)"] {
                segments.append((plain, false))
            } else { break }
            index += 1
        }
        if !segments.isEmpty, let value = decode2231(segments: segments) { return value }
        guard let plain = lowered[key] else { return nil }
        let decoded = decodeHeader(plain).trimmingCharacters(in: .whitespaces)
        return decoded.isEmpty ? nil : decoded
    }

    private static func decode2231(segments: [(String, Bool)]) -> String? {
        var charset: String?
        var bytes = Data()
        for (offset, segment) in segments.enumerated() {
            var value = segment.0
            if segment.1 {
                if offset == 0 {
                    let pieces = value.split(separator: "'", maxSplits: 2, omittingEmptySubsequences: false)
                    if pieces.count == 3 {
                        charset = String(pieces[0])
                        value = String(pieces[2])
                    }
                }
                bytes += percentDecoded(value)
            } else {
                bytes += Data(value.utf8)
            }
        }
        let decoded = text(bytes, charset: charset ?? "utf-8").trimmingCharacters(in: .whitespaces)
        return decoded.isEmpty ? nil : decoded
    }

    private static func percentDecoded(_ value: String) -> Data {
        let bytes = Array(value.utf8)
        var out = [UInt8]()
        var index = 0
        while index < bytes.count {
            if bytes[index] == UInt8(ascii: "%"), index + 2 < bytes.count,
               let high = hexValue(bytes[index + 1]), let low = hexValue(bytes[index + 2]) {
                out.append(high << 4 | low)
                index += 3
            } else {
                out.append(bytes[index])
                index += 1
            }
        }
        return Data(out)
    }

    /// "Name <address>", or the address alone, as a From header reads.
    static func mailbox(name: String?, address: String) -> String {
        guard let name = name?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return address }
        let needsQuotes = name.contains(where: { ",;<>@\"".contains($0) })
        let shown = needsQuotes ? "\"\(name.replacingOccurrences(of: "\"", with: "'"))\"" : name
        return address.isEmpty ? shown : "\(shown) <\(address)>"
    }

    // MARK: Text

    /// Line breaks normalised to "\n".
    static func plainText(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    /// Rendered text of an HTML part, close to what a mail app shows: whitespace in the source
    /// collapses, block elements, table cells and `<br>` break lines, inline elements join their
    /// text without a space, an image becomes U+FFFC (as in text a mail app returns), entities are
    /// decoded (`MailHTML`). Markup is never loaded or rendered by a web engine.
    static func htmlText(_ html: String) -> String {
        var text = html
            .replacingRegex(#"(?s)<!--.*?-->"#, with: "")
            .replacingRegex(#"(?s)<!--.*$"#, with: "")
            .replacingRegex(#"(?is)<(script|style|head|title|template|noscript)\b[^>]*>.*?</\1\s*>"#, with: "")
            .replacingRegex(#"(?is)<(?:script|style|head|title|template|noscript)\b[^>]*>.*$"#, with: "")
            .replacingRegex(#"(?is)<!DOCTYPE[^>]*>"#, with: "")
            .replacingRegex(#"[ \t\r\n\f]+"#, with: " ")
        text = text
            .replacingRegex(#"(?i)<img\b[^>]*>"#, with: "\u{FFFC}")
            .replacingRegex(#"(?i)<br\b[^>]*>"#, with: "\n")
            .replacingRegex(#"(?i)</?(?:p|div|tr|td|th|li|ul|ol|dl|dt|dd|h[1-6]|table|thead|tbody|tfoot|caption|blockquote|section|article|header|footer|nav|aside|main|center|pre|address|figure|figcaption|hr|form|fieldset)\b[^>]*>"#, with: "\n")
            .replacingRegex(#"<[^>]*>"#, with: "")
        text = MailHTML.decodeEntities(text)
        var lines = [String]()
        var blank = 0
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            if trimmed.isEmpty {
                blank += 1
                if blank == 1, !lines.isEmpty { lines.append("") }
            } else {
                blank = 0
                lines.append(trimmed)
            }
        }
        while lines.last == "" { lines.removeLast() }
        return lines.joined(separator: "\n")
    }
}
