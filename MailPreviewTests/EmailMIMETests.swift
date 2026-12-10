import CoreGraphics
import CoreText
import Foundation
import Network
import NIOCore
import NIOIMAP
import Security
import Testing
@testable import OboloImport

/// Decoding of IMAP parts, part planning, the read-only allow-list and error mapping: no network.
struct EmailMIMETests {
    // MARK: Transfer encodings and charsets

    @Test func quotedPrintableAndBase64DecodeInTheirCharsets() {
        let qp = Data("Totale: 9,99 =E2=82=AC=\r\n al mese\r\nCaff=C3=A8 =3D ok".utf8)
        #expect(EmailMIME.text(EmailMIME.decodeTransfer(qp, encoding: "Quoted-Printable"), charset: "UTF-8")
            == "Totale: 9,99 € al mese\r\nCaffè = ok")
        let latin = Data("Quittung f=FCr M=E4rz: 7,00 =80".utf8)
        #expect(EmailMIME.text(EmailMIME.decodeTransfer(latin, encoding: "quoted-printable"), charset: "iso-8859-1")
            == "Quittung für März: 7,00 €")
        let cp1252 = Data([0x54, 0x6F, 0x74, 0x61, 0x6C, 0x3A, 0x20, 0x31, 0x32, 0x2C, 0x35, 0x30, 0x20, 0x80, 0x20, 0x93, 0x4F, 0x4B, 0x94])
        let wrapped = Data(cp1252.base64EncodedString().enumerated().map { $0.offset > 0 && $0.offset % 8 == 0 ? "\r\n\($0.element)" : String($0.element) }.joined().utf8)
        #expect(EmailMIME.text(EmailMIME.decodeTransfer(wrapped, encoding: "base64"), charset: "\"windows-1252\"") == "Total: 12,50 € “OK”")
        let cyrillic = Data([0xD1, 0xF7, 0xE5, 0xF2])
        #expect(EmailMIME.text(cyrillic, charset: "windows-1251") == "Счет")
        let euro15 = Data([0xA4, 0x20, 0x35])
        #expect(EmailMIME.text(euro15, charset: "ISO-8859-15") == "€ 5")
        // Undeclared and unknown: UTF-8 when valid, else Windows-1252. Mislabelled UTF-8 is lossy, never empty.
        #expect(EmailMIME.text(Data("Caffè".utf8), charset: nil) == "Caffè")
        #expect(EmailMIME.text(Data([0x43, 0x61, 0x66, 0x66, 0xE8]), charset: "x-made-up") == "Caffè")
        #expect(EmailMIME.text(Data([0x41, 0xFF, 0x42]), charset: "utf-8").hasPrefix("A"))
        #expect(EmailMIME.decodeBase64(Data("SGVsbG8".utf8)) == Data("Hello".utf8))
    }

    @Test func encodedWordsInSubjectsAndNamesDecode() {
        #expect(EmailMIME.decodeHeader("=?UTF-8?B?UmljZXZ1dGEgZGkgcGFnYW1lbnRvIOKAkyBCcmFtYmxlcG9ydA==?=") == "Ricevuta di pagamento – Brambleport")
        #expect(EmailMIME.decodeHeader("=?ISO-8859-1?Q?Caf=E9_Lumi=E8re?= <billing@cafelumiere.example>") == "Café Lumière <billing@cafelumiere.example>")
        // Adjacent words are joined without the space between them, also mid-character.
        #expect(EmailMIME.decodeHeader("=?utf-8?B?UXVpbGx3YXZlIOKC?= =?utf-8?B?rCA5LDk5?=") == "Quillwave € 9,99")
        #expect(EmailMIME.decodeHeader("Your =?utf-8?q?receipt?=\r\n from Quillwave") == "Your receipt from Quillwave")
        #expect(EmailMIME.decodeHeader("=?windows-1252?Q?=93Plus=94_plan?=") == "“Plus” plan")
        #expect(EmailMIME.decodeHeader("Plain subject") == "Plain subject")
        let raw = Array("Rechnung für März".utf8)
        #expect(EmailMIME.headerString(raw) == "Rechnung für März")
        #expect(EmailMIME.headerString([0x52, 0xE9, 0x73, 0x75, 0x6D, 0xE9]) == "Résumé")
    }

    @Test func attachmentNamesDecodeFromRFC2231AndRFC2047() {
        #expect(EmailMIME.parameter("filename", in: ["FILENAME*": "UTF-8''fattura%20n.%2012%20%E2%80%93%20marzo.pdf"]) == "fattura n. 12 – marzo.pdf")
        #expect(EmailMIME.parameter("filename", in: ["filename*0*": "iso-8859-1'fr'facture%20", "filename*1": "d%E9cembre", "filename*2*": "%E9.pdf"])
            == "facture d%E9cembreé.pdf")
        #expect(EmailMIME.parameter("filename", in: ["filename*0": "invoice-", "filename*1": "2026.pdf"]) == "invoice-2026.pdf")
        #expect(EmailMIME.parameter("name", in: ["name": "=?UTF-8?Q?Ricevuta_n=C2=B0_4.pdf?="]) == "Ricevuta n° 4.pdf")
        let part = EmailMIME.Part(section: [2], type: "application", subtype: "octet-stream",
                                  parameters: ["name": "ignored.bin"], dispositionParameters: ["filename*": "utf-8''Rechnung%20M%C3%A4rz.pdf"])
        #expect(part.filename == "Rechnung März.pdf" && EmailMIME.isPDF(part))
    }

    @Test func htmlBecomesLinesLikeAMailApp() {
        let html = """
        <html><head><style>p { color: red }</style><title>Receipt</title></head>
        <body><!-- tracking --><script>alert(1)</script>
          <table><tr><td><img src="cid:logo"></td></tr>
            <tr><td>Order ID:<span>QW-1042</span></td></tr>
            <tr><td>Quillwave   Plus</td><td>9,99&nbsp;&euro;</td></tr></table>
          <p>Renews 4&nbsp;January 2027<br>Thank&#39;s &amp; goodbye</p>
        </body></html>
        """
        #expect(EmailMIME.htmlText(html) == "\u{FFFC}\n\nOrder ID:QW-1042\n\nQuillwave Plus\n\n9,99 €\n\nRenews 4 January 2027\nThank's & goodbye")
    }

    // MARK: Part plans

    private static func leaf(_ section: [Int], _ type: String, _ subtype: String, size: Int = 1_000, filename: String? = nil,
                             disposition: String? = nil, encoding: String = "base64") -> EmailMIME.Part {
        var part = EmailMIME.Part(section: section, type: type, subtype: subtype, parameters: ["charset": "utf-8"],
                                  encoding: encoding, size: size, disposition: disposition)
        if let filename { part.dispositionParameters["filename"] = filename; part.disposition = disposition ?? "attachment" }
        return part
    }

    private static func multipart(_ section: [Int], _ subtype: String, _ children: [EmailMIME.Part]) -> EmailMIME.Part {
        EmailMIME.Part(section: section, type: "multipart", subtype: subtype, children: children)
    }

    @Test func plansReadTextPartsAndBillingPDFsOnly() {
        let plain = Self.leaf([1], "text", "plain")
        #expect(EmailMIME.plan(plain, readAllPDFs: false).texts.map(\.section) == [[1]])
        let html = Self.leaf([1], "text", "html")
        #expect(EmailMIME.plan(html, readAllPDFs: false).texts.map(\.section) == [[1]])
        let alternative = Self.multipart([], "alternative", [Self.leaf([1], "text", "plain"), Self.leaf([2], "text", "html")])
        #expect(EmailMIME.plan(alternative, readAllPDFs: false).texts.map(\.section) == [[1], [2]])
        // Mixed: related(alternative(plain, html), image) + a billing PDF + a contract under a generic name + notes.txt.
        let nested = Self.multipart([], "mixed", [
            Self.multipart([1], "related", [
                Self.multipart([1, 1], "alternative", [Self.leaf([1, 1, 1], "text", "plain"), Self.leaf([1, 1, 2], "text", "html")]),
                Self.leaf([1, 2], "image", "png", filename: "logo.png", disposition: "inline"),
            ]),
            Self.leaf([2], "application", "pdf", filename: "invoice-2026-11.pdf"),
            Self.leaf([3], "application", "octet-stream", filename: "document.PDF"),
            Self.leaf([4], "text", "plain", filename: "notes.txt"),
        ])
        let billing = EmailMIME.plan(nested, readAllPDFs: false)
        #expect(billing.texts.map(\.section) == [[1, 1, 1], [1, 1, 2]])
        #expect(billing.pdfs.map(\.section) == [[2]])
        let all = EmailMIME.plan(nested, readAllPDFs: true)
        #expect(all.pdfs.map(\.section) == [[2], [3]])
        // At most three PDFs, and none above the size cap.
        let many = Self.multipart([], "mixed", [Self.leaf([1], "text", "plain")] + (2...6).map {
            Self.leaf([$0], "application", "pdf", size: $0 == 2 ? EmailMIME.maxPDFBytes + 1 : 1_000, filename: "receipt-\($0).pdf")
        })
        let capped = EmailMIME.plan(many, readAllPDFs: false)
        #expect(capped.pdfs.map(\.section) == [[3], [4], [5]] && capped.oversizedPDFs == 1)
        // A forwarded message's text is read; an attached message counts as part of the mail.
        let forwarded = Self.multipart([], "mixed", [
            Self.leaf([1], "text", "plain"),
            EmailMIME.Part(section: [2], type: "message", subtype: "rfc822", children: [
                Self.multipart([2], "alternative", [Self.leaf([2, 1], "text", "plain"), Self.leaf([2, 2], "text", "html")]),
            ]),
        ])
        #expect(EmailMIME.plan(forwarded, readAllPDFs: false).texts.map(\.section) == [[1], [2, 1], [2, 2]])
    }

    @Test func messageCarriesSectionsBodyAndPDFTextWithoutARawSource() throws {
        let structure = Self.multipart([], "mixed", [
            Self.multipart([1], "alternative", [Self.leaf([1, 1], "text", "plain", encoding: "quoted-printable"),
                                                Self.leaf([1, 2], "text", "html")]),
            Self.leaf([2], "application", "pdf", filename: "invoice.pdf"),
        ])
        let plan = EmailMIME.plan(structure, readAllPDFs: false)
        let pdf = Self.pdf("Invoice QW-1042 Quillwave Plus 9,99 EUR")
        let message = EmailMIME.message(structure: structure, plan: plan,
                                        texts: ["1.1": Data("Quillwave Plus: 9,99 =E2=82=AC".utf8),
                                                "1.2": Data("<p>Quillwave <b>Plus</b></p><p>9,99&nbsp;&euro;</p>".utf8.map { $0 }).base64EncodedData()],
                                        pdfs: ["2": pdf.base64EncodedData(options: .lineLength76Characters)],
                                        subject: "Your receipt", sender: "Quillwave <billing@quillwave.example>",
                                        recipient: "Ada Rowe <ada.rowe@example.com>", messageID: "qw-1042@quillwave.example")
        #expect(message.body == "Quillwave Plus\n\n9,99 €")
        #expect(message.receiptSections == ["Quillwave Plus: 9,99 €", "Quillwave Plus\n\n9,99 €"])
        #expect(message.source.isEmpty && message.pdfCount == 1)
        let pdfText = try #require(message.pdfTexts?.first)
        #expect(pdfText.contains("QW-1042"))
        // Extraction reads the carried PDF text and recipient as it reads them from Apple Mail's raw source.
        let document = MailExtraction.Document(message, date: Date(), messageID: "qw-1042@quillwave.example")
        #expect(document.attachmentLines.contains { $0.contains("QW-1042") })
        #expect(document.recipient == "Ada Rowe <ada.rowe@example.com>")
    }

    /// A one-page PDF with `text` on it, made with CoreGraphics.
    static func pdf(_ text: String) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 400, height: 200)
        let context = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, nil)!
        context.beginPDFPage(nil)
        let font = CTFontCreateWithName("Helvetica" as CFString, 12, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [kCTFontAttributeName as NSAttributedString.Key: font]))
        context.textPosition = CGPoint(x: 20, y: 100)
        CTLineDraw(line, context)
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    // MARK: Apple receipts through HTML

    /// The fixture as HTML a mail server could hold: one block per line, U+FFFC as an image,
    /// U+2028 as `<br>`, U+00A0 as `&nbsp;`, indented source with newlines. Synthetic: it shows that
    /// the HTML-to-text rules keep the line structure the parser reads, not what Apple's own
    /// markup looks like.
    private static func html(_ fixture: AppleFixture, cells: Bool) -> String {
        let rows = fixture.lines.map { line -> String in
            let escaped = line.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\u{00A0}", with: "&nbsp;")
                .replacingOccurrences(of: "\u{FFFC}", with: "<img src=\"cid:icon\" alt=\"\" width=\"42\">")
                .replacingOccurrences(of: "\u{2028}", with: "<br>\n        ")
            return cells ? "<tr>\n      <td class=\"cell\">\n        \(escaped)\n      </td>\n    </tr>" : "<div>\n      \(escaped)\n    </div>"
        }
        let body = rows.joined(separator: "\n    ")
        return cells ? "<html><body><table>\n    \(body)\n  </table></body></html>" : "<html><body>\n    \(body)\n</body></html>"
    }

    @Test(arguments: AppleFixtures.all)
    func appleFixturesReadTheSameFromHTML(_ fixture: AppleFixture) {
        let date = ISO8601DateFormatter().date(from: fixture.date + "T12:00:00Z")!
        let expected = AppleReceipt.parse(BillingMessage(subject: fixture.subject, sender: fixture.sender, body: fixture.body, source: ""), date: date)
        for cells in [false, true] {
            let text = EmailMIME.htmlText(Self.html(fixture, cells: cells))
            let message = BillingMessage(subject: fixture.subject, sender: fixture.sender, body: text, source: "", receiptSections: [text])
            #expect(AppleReceipt.parse(message, date: date) == expected, "cells: \(cells)")
        }
    }

    // MARK: Read-only allow-list

    @Test func allowListRefusesWritesAndFetchesThatMarkMail() throws {
        let set = try #require(IMAPAccountSession.uidSet([3, 4, 5, 9]))
        #expect(String(describing: set).contains("3:5") || String(reflecting: set).contains("3:5"))
        for command: Command in [.capability, .noop, .logout, .login(username: "a", password: "b"), .examine(.inbox),
                                 .uidSearch(key: .all), .uidFetch(set, [.uid, .envelope, .bodyStructure(extensions: true),
                                 .bodySection(peek: true, SectionSpecifier(part: [1], kind: .complete), nil)], [])] {
            #expect(throws: Never.self) { try IMAPCommandPolicy.check(command) }
        }
        let forbidden: [Command] = [
            .select(.inbox), .create(.inbox, []), .delete(.inbox), .rename(from: .inbox, to: .inbox, parameters: [:]),
            .subscribe(.inbox), .unsubscribe(.inbox), .expunge, .uidExpunge(set), .close, .startTLS,
            .uidStore(set, [], .flags(.add(silent: true, list: [.seen]))), .store(.set([1...1]), [], .flags(.add(silent: true, list: [.seen]))),
            .uidCopy(set, .inbox), .uidMove(set, .inbox), .copy(.set([1...1]), .inbox), .move(.set([1...1]), .inbox),
            .uidFetch(set, [.bodySection(peek: false, SectionSpecifier(part: [1], kind: .complete), nil)], []),
            .uidFetch(set, [.rfc822], []), .uidFetch(set, [.rfc822Text], []), .fetch(.set([1...1]), [.uid], []),
            .search(key: .all), .idleStart, .enable([]),
        ]
        for command in forbidden {
            #expect(throws: EmailError.self) { try IMAPCommandPolicy.check(command) }
        }
    }

    // MARK: Errors

    @Test func refusedSignInsMapByCodeAndWording() {
        let password = "Tr0ub4dor&3-sample"
        func map(_ code: ResponseTextCode?, _ text: String) -> EmailError { IMAPFailure.signIn(ResponseText(code: code, text: text), password: password) }
        #expect(map(.authenticationFailed, "Invalid credentials (Failure)") == .signInRefused(serverText: "Invalid credentials (Failure)"))
        #expect(map(nil, "LOGIN failed.") == .signInRefused(serverText: "LOGIN failed."))
        #expect(map(.alert, "Application-specific password required: https://support.example.com/answer/1 (Failure)")
            == .appPasswordRequired(serverText: "Application-specific password required: https://support.example.com/answer/1 (Failure)"))
        #expect(map(.authenticationFailed, "Use an app password for mail apps") == .appPasswordRequired(serverText: "Use an app password for mail apps"))
        #expect(map(.alert, "Please log in via your web browser: https://support.example.com/answer/2 (Failure)")
            == .passwordSignInNotAllowed(serverText: "Please log in via your web browser: https://support.example.com/answer/2 (Failure)"))
        #expect(map(.alert, "Your account is not enabled for IMAP use.") == .passwordSignInNotAllowed(serverText: "Your account is not enabled for IMAP use."))
        #expect(map(.authenticationFailed, "BasicAuth is disabled for this organisation") == .passwordSignInNotAllowed(serverText: "BasicAuth is disabled for this organisation"))
        #expect(map(.authorizationFailed, "Not permitted") == .passwordSignInNotAllowed(serverText: "Not permitted"))
        #expect(map(.contactAdmin, "Ask your administrator") == .passwordSignInNotAllowed(serverText: "Ask your administrator"))
        #expect(map(.unavailable, "Try later") == .serverUnavailable(serverText: "Try later"))
        // A server that echoes the password never gets it into the error.
        let echoed = map(.authenticationFailed, "Wrong password \(password) for ada")
        #expect(echoed == .signInRefused(serverText: "Wrong password ••• for ada"))
        #expect(!String(describing: echoed).contains(password) && !String(reflecting: echoed).contains(password))
    }

    @Test func connectionFailuresMapToTheirKinds() {
        #expect(IMAPFailure.classify(NWError.dns(DNSServiceErrorType(kDNSServiceErr_NoSuchRecord)), connecting: true) == .serverNotFound)
        #expect(IMAPFailure.classify(NWError.posix(.ETIMEDOUT), connecting: true) == .timedOut)
        #expect(IMAPFailure.classify(NWError.posix(.ECONNREFUSED), connecting: true) == .couldNotConnect)
        #expect(IMAPFailure.classify(IMAPTransportError.connectionClosed, connecting: false) == .connectionLost)
        #expect(IMAPFailure.classify(IMAPTransportError.connectionClosed, connecting: true) == .unexpectedServer)
        #expect(IMAPFailure.classify(IMAPTransportError.unexpectedGreeting, connecting: true) == .unexpectedServer)
        #expect(IMAPFailure.classify(ByteToMessageDecoderError.PayloadTooLargeError(), connecting: false) == .unreadableResponse)
        #expect(IMAPFailure.classify(NWError.tls(errSSLXCertChainInvalid), connecting: true) == .certificateNotTrusted)
        #expect(IMAPFailure.classify(NWError.tls(errSSLProtocol), connecting: true) == .unexpectedServer)
        #expect(EmailError.messageUnavailable.isMessageLevel && EmailError.commandRejected.isMessageLevel)
        #expect(!EmailError.connectionLost.isMessageLevel && !EmailError.timedOut.isMessageLevel && !EmailError.signInRefused(serverText: nil).isMessageLevel)
    }

    @Test func accountDescriptionsNeverHoldThePassword() {
        let account = EmailAccount(host: "imap.example.com", username: "ada.rowe@example.com", password: "Tr0ub4dor&3-sample",
                                   address: "ada.rowe@example.com", holderName: "Ada Rowe")
        var dumped = ""
        dump(account, to: &dumped)
        for text in [String(describing: account), String(reflecting: account), dumped, "\(account)"] {
            #expect(!text.contains("Tr0ub4dor"))
        }
    }

    // MARK: Folders and window

    @Test func foldersFollowSpecialUseFlagsAndTheMailNameRules() {
        func folder(_ name: String, _ attributes: [String] = []) -> IMAPFolder {
            IMAPFolder(name: Array(name.utf8), components: name.split(separator: "/").map(String.init),
                       attributes: Set(attributes.map { $0.lowercased() }))
        }
        let gmail = [folder("INBOX"), folder("[Gmail]", ["\\Noselect", "\\HasChildren"]), folder("[Gmail]/Tutti i messaggi", ["\\All"]),
                     folder("[Gmail]/Cestino", ["\\Trash"]), folder("Ricevute")]
        #expect(IMAPFolder.select(gmail).map(\.label) == ["Tutti i messaggi"])
        let other = [folder("INBOX"), folder("Entrées"), folder("Bin", ["\\Trash"]), folder("Spam", ["\\Junk"]), folder("Bozze", ["\\Drafts"]),
                     folder("Sent Messages", ["\\Sent"]), folder("Corbeille"), folder("Archive", ["\\Archive"]), folder("Parent", ["\\Noselect"]),
                     folder("Flagged", ["\\Flagged"]), folder("Outbox")]
        #expect(IMAPFolder.select(other).map(\.label) == ["INBOX", "Entrées", "Archive"])
    }

    @Test func windowIsTwoYearsOfWholeDaysNewestFirst() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let now = ISO8601DateFormatter().date(from: "2026-12-03T10:00:00Z")!
        let window = EmailScanWindow(now: now, calendar: calendar)
        #expect(window.start == ISO8601DateFormatter().date(from: "2024-12-03T00:00:00Z")!)
        #expect(window.end == ISO8601DateFormatter().date(from: "2026-12-04T00:00:00Z")!)
        #expect(window.months.count == 25 && window.months.first?.lowerBound == ISO8601DateFormatter().date(from: "2026-12-01T00:00:00Z")!)
        #expect(window.months.last?.lowerBound == window.start)
        #expect(zip(window.months, window.months.dropFirst()).allSatisfy { $0.lowerBound == $1.upperBound })
        #expect(window.quarters.count == 9 && window.quarters.first?.upperBound == window.end && window.quarters.last?.lowerBound == window.start)
        // The 13-month window of Apple Mail stays as it was.
        #expect(MailScanWindow(now: now, calendar: calendar).months.count == 14)
    }

    // MARK: Hardening regressions

    @Test func base64StopsAtPaddingAndIgnoresTrailingFooters() {
        let payload = Data("SGVsbG8= -- mailing list footer --".utf8)
        #expect(String(decoding: EmailMIME.decodeBase64(payload), as: UTF8.self) == "Hello")
    }

    @Test func charsetLookupPreservesInternalHyphenIAndStripsSuffixOnly() {
        // iso-8859-8-i (RFC 1556 suffix) still decodes Hebrew bytes.
        let hebrew = Data([0xE0, 0xE1]) // אב in ISO-8859-8
        #expect(EmailMIME.text(hebrew, charset: "iso-8859-8-i") == "אב")
        // x-mac-icelandic contains "-i" internally and must not be mangled into "x-maccelandic".
        let icelandic = Data([0xDC]) // Ý in Mac Icelandic (0xDC in Windows-1252 is Ü)
        #expect(EmailMIME.text(icelandic, charset: "x-mac-icelandic") != "Ü")
    }

    @Test func htmlTextStripsUnclosedTruncatedStyleAndCommentTails() {
        let truncated = "<p>Receipt total €9.99</p><style>.body { color: red; /* truncated"
        #expect(EmailMIME.htmlText(truncated) == "Receipt total €9.99")
        let truncatedComment = "<p>Amount €12.00</p><!-- hidden comment cut off"
        #expect(EmailMIME.htmlText(truncatedComment) == "Amount €12.00")
    }

    @Test func deeplyNestedMIMETreeDoesNotOverflowStack() {
        var node = EmailMIME.Part(section: [1], type: "text", subtype: "plain")
        for depth in 0..<80 {
            node = EmailMIME.Part(section: [depth], type: "multipart", subtype: "mixed", children: [node])
        }
        let plan = EmailMIME.plan(node, readAllPDFs: false)
        #expect(plan.texts.isEmpty)
        #expect(EmailMIME.displayText(node, ["1": "hello"]).isEmpty)
    }

    @Test func rfc2231EmptyExtendedParameterFallsBackToPlain() {
        let params = ["filename*": "   ", "filename": "invoice.pdf"]
        #expect(EmailMIME.parameter("filename", in: params) == "invoice.pdf")
    }

    @Test func nonGregorianCalendarsProduceValidGregorianIMAPDays() {
        let date = ISO8601DateFormatter().date(from: "2026-12-03T10:00:00Z")!
        for identifier in [Calendar.Identifier.buddhist, .japanese, .islamicCivil, .hebrew] {
            var calendar = Calendar(identifier: identifier)
            calendar.timeZone = .gmt
            let day = IMAPAccountSession.day(date, calendar)
            #expect(day.year == 2026 && day.month == 12 && day.day == 3)
        }
    }

    @Test func uidSetHandlesEmptyDuplicatesAndUInt32Max() {
        #expect(IMAPAccountSession.uidSet([]) == nil)
        #expect(IMAPAccountSession.uidSet([5, 5, 6, UInt32.max, UInt32.max]) != nil)
    }

    @Test func serverTextStripsControlAndBidiCharactersAndConfigurationSanitizesPort() {
        let hostile = "Auth\r\nfailed \u{202E}evil\u{0007} text"
        #expect(IMAPFailure.serverText(hostile, password: "") == "Auth failed evil text")
        let account = EmailAccount(host: " imap.example.com\n", port: 0, username: "a", password: "b", address: "a@example.com")
        let config = IMAPAccountSession.configuration(for: account)
        let endpointText = String(describing: config.endpoint)
        #expect(endpointText.contains("imap.example.com") && !endpointText.contains("\n") && endpointText.contains("993"))
        #expect(IMAPFailure.classify(NWError.tls(errSSLHostNameMismatch), connecting: true) == .certificateNotTrusted)
        #expect(IMAPFailure.classify(NWError.tls(errSecNotTrusted), connecting: true) == .certificateNotTrusted)
    }

    @Test func gmailChunkedHandlesEmptyInputAndDuplicateFoldersDeduplicate() {
        #expect(GmailNarrowing.Terms.chunked([], size: 12).isEmpty)
        #expect(GmailNarrowing.Terms.chunked(["a"], size: 0).isEmpty)
        let inbox = IMAPFolder(name: Array("INBOX".utf8), components: ["INBOX"], attributes: [])
        #expect(IMAPFolder.select([inbox, inbox]).count == 1)
    }
}
