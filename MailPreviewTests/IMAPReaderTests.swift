import Foundation
import Testing
@testable import OboloImport

/// The IMAP reader against `ScriptedIMAPServer`: a local socket, sample mail, no real server.
@MainActor
@Suite(.serialized)
struct IMAPReaderTests {
    static let now = Date(timeIntervalSince1970: 1_796_126_400) // 1 December 2026, 12:00 GMT
    static let password = "Tr0ub4dor&3-sample"
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()
    static let quick = IMAPTimeouts(connect: .seconds(3), command: .seconds(5), perMegabyte: .seconds(2))

    static func day(_ text: String) -> Date { ISO8601DateFormatter().date(from: text + "T09:30:00Z")! }

    static func receipt(_ uid: UInt32, _ date: String, brand: String, amount: String, messageID: String? = nil,
                        body: TestPart? = nil) -> TestMail {
        let domain = brand.lowercased() + ".example"
        return TestMail(uid: uid, date: day(date), messageID: messageID ?? "<\(uid).\(date)@\(domain)>", fromName: brand,
                        from: "billing@\(domain)", subject: "Your \(brand) receipt",
                        body: body ?? .text("plain", "Brand: \(brand)\r\nAmount: \(amount)\r\n"))
    }

    static func newsletter(_ uid: UInt32, _ date: String) -> TestMail {
        TestMail(uid: uid, date: day(date), messageID: "<n\(uid)@news.example>", fromName: "Tidewater Weekly",
                 from: "news@tidewater.example", subject: "This week on Tidewater", body: .text("plain", "Stories of the week"))
    }

    static func serve(_ script: ScriptedIMAPServer.Script) throws -> ScriptedIMAPServer { try ScriptedIMAPServer(script) }

    static func prepare(_ servers: [ScriptedIMAPServer]) async throws -> EmailScanPlan {
        try await EmailImport.prepare(accounts: servers.map { $0.account() }, now: now, calendar: calendar, timeouts: quick)
    }

    /// Every page of one scope.
    static func listAll(_ plan: EmailScanPlan, _ index: Int) async throws -> (pages: [MailScan.Page], ids: [String]) {
        var pages = [MailScan.Page]()
        var token: String?
        repeat {
            let page = try await plan.source.list(index, token)
            pages.append(page)
            token = page.nextToken
        } while token != nil
        return (pages, pages.flatMap(\.ids))
    }

    static func index(_ plan: EmailScanPlan, month: String, folder: String? = nil, kind: EmailSearch.Kind = .folder) -> Int {
        let start = ISO8601DateFormatter().date(from: month + "-01T00:00:00Z")!
        return plan.searches.firstIndex { search in
            search.kind == kind && (folder == nil || search.folder.label == folder) &&
                search.period.contains(start.addingTimeInterval(86_400 * 3))
        }!
    }

    // MARK: Listing

    @Test func listsByPeriodInBatchesAndKeepsBillingMailOnTheMac() async throws {
        // Over `EmailScanSource.smallFolderLimit` in the window: each month is searched on the server.
        var mails = (0..<320).map { Self.receipt(UInt32(1_000 + $0), "2026-11-\(String(format: "%02d", 1 + $0 % 28))", brand: "Quillwave", amount: "9.99") }
        mails += (0..<50).map { Self.newsletter(UInt32(2_000 + $0), "2026-11-\(String(format: "%02d", 1 + $0 % 28))") }
        mails.append(Self.receipt(5, "2026-10-31", brand: "Quillwave", amount: "9.99"))
        let server = try Self.serve(.init(folders: [TestFolder(name: "INBOX", mails: mails)]))
        defer { server.shutdown() }
        let plan = try await Self.prepare([server])
        defer { Task { await plan.close() } }

        // Two years of months, newest first.
        #expect(plan.searches.count == 25 && plan.scopes.count == 25)
        #expect(zip(plan.searches, plan.searches.dropFirst()).allSatisfy { $0.period.upperBound >= $1.period.upperBound })
        #expect(plan.scopes[1].label.hasSuffix("in INBOX") && plan.scopes[1].logName == "imapFolder")

        let (pages, ids) = try await Self.listAll(plan, Self.index(plan, month: "2026-11"))
        #expect(pages.count == 4 && pages.map(\.examined) == [100, 100, 100, 70])
        #expect(ids.count == 320 && Set(ids).count == 320)
        let searches = server.commands.filter { $0.hasPrefix("UID SEARCH") }
        // The folder's survey over the whole window, then the month.
        #expect(searches.first?.contains("SINCE 1-Dec-2024") == true && searches.first?.contains("BEFORE 2-Dec-2026") == true)
        #expect(searches.contains { $0.contains("SINCE 1-Nov-2026") && $0.contains("BEFORE 1-Dec-2026") })
        let fetches = server.commands.filter { $0.hasPrefix("UID FETCH") }
        #expect(fetches.count == 4 && fetches.allSatisfy { !$0.contains("BODY") })
        // The server is never asked to search by subject words.
        #expect(!searches.contains { $0.contains("SUBJECT") || $0.contains("TEXT") })
        let header = try await plan.source.header(ids[0])
        #expect(header.subject == "Your Quillwave receipt" && header.sender.contains("billing@quillwave.example"))
    }

    /// Commands the server received while each folder was open, by folder name.
    static func commandsByFolder(_ commands: [String]) -> [String: [String]] {
        var open: String?
        var result = [String: [String]]()
        for command in commands {
            if command.hasPrefix("EXAMINE ") {
                open = String(command.dropFirst("EXAMINE ".count)).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            }
            if let open, command.hasPrefix("EXAMINE ") || command.hasPrefix("UID ") { result[open, default: []].append(command) }
        }
        return result
    }

    @Test func foldersWithNothingInTheWindowCostOneCommandForTheWholePlan() async throws {
        let inbox = [Self.receipt(1, "2026-11-04", brand: "Quillwave", amount: "9.99"), Self.receipt(2, "2026-06-04", brand: "Quillwave", amount: "9.99"),
                     Self.receipt(3, "2025-01-04", brand: "Quillwave", amount: "9.99"), Self.newsletter(4, "2025-01-05")]
        let old = [Self.receipt(1, "2023-05-05", brand: "Brambleport", amount: "4.50"), Self.receipt(2, "2024-11-30", brand: "Brambleport", amount: "4.50")]
        let server = try Self.serve(.init(folders: [TestFolder(name: "INBOX", mails: inbox), TestFolder(name: "Empty"), TestFolder(name: "Old", mails: old)]))
        defer { server.shutdown() }
        let plan = try await Self.prepare([server])
        defer { Task { await plan.close() } }
        #expect(plan.searches.count == 25 * 3)
        var found = [String]()
        for index in plan.searches.indices { found += try await Self.listAll(plan, index).ids }
        #expect(found.count == 3 && Set(found).count == 3)
        // Newest first: each receipt comes in the month it was received.
        #expect(found == ["1.2026-11-04@quillwave.example", "2.2026-06-04@quillwave.example", "3.2025-01-04@quillwave.example"])
        let byFolder = Self.commandsByFolder(server.commands)
        #expect(byFolder["Empty"]?.count == 1) // EXAMINE; EXISTS 0 answers all 25 months
        #expect(byFolder["Old"]?.count == 2 && byFolder["Old"]?.last?.hasPrefix("UID SEARCH") == true) // one window search
        #expect(byFolder["INBOX"]?.count == 3) // EXAMINE, the window search, one envelope fetch
        #expect(server.commands.filter { $0.hasPrefix("UID SEARCH") }.count == 2)
    }

    @Test func specialUseFlagsAreAskedForWhenTheServerOffersThem() async throws {
        let folders = [TestFolder(name: "INBOX", mails: [Self.receipt(1, "2026-11-04", brand: "Quillwave", amount: "9.99")]),
                       TestFolder(name: "Rubbish", attributes: ["\\Trash"]), TestFolder(name: "Promotions", attributes: ["\\Junk"])]
        let flagged = try Self.serve(.init(capabilities: ["IMAP4rev1", "SPECIAL-USE"], folders: folders, specialUseOnRequest: true))
        defer { flagged.shutdown() }
        let plan = try await Self.prepare([flagged])
        defer { Task { await plan.close() } }
        #expect(Set(plan.searches.map(\.folder.label)) == ["INBOX"])
        #expect(flagged.commands.filter { $0.hasPrefix("LIST") } == ["LIST \"\" \"*\" RETURN (SPECIAL-USE)"] ||
            flagged.commands.filter { $0.hasPrefix("LIST") }.allSatisfy { $0.contains("RETURN (SPECIAL-USE)") })

        // A server that refuses it is listed plainly; without flags, only names can exclude folders.
        let refusing = try Self.serve(.init(capabilities: ["IMAP4rev1", "LIST-EXTENDED"], folders: folders,
                                            specialUseOnRequest: true, rejectListReturn: true))
        defer { refusing.shutdown() }
        let fallback = try await Self.prepare([refusing])
        defer { Task { await fallback.close() } }
        #expect(Set(fallback.searches.map(\.folder.label)) == ["INBOX", "Rubbish", "Promotions"])
        #expect(refusing.commands.filter { $0.hasPrefix("LIST") }.count == 2)

        // Without the capability, the plain LIST alone.
        let plain = try Self.serve(.init(folders: folders))
        defer { plain.shutdown() }
        let unflagged = try await Self.prepare([plain])
        defer { Task { await unflagged.close() } }
        #expect(Set(unflagged.searches.map(\.folder.label)) == ["INBOX"])
        #expect(plain.commands.filter { $0.hasPrefix("LIST") }.allSatisfy { !$0.contains("RETURN") })
    }

    @Test func foldersFollowFlagsDecodeNamesAndSkipTrashJunkAndDrafts() async throws {
        let folders = [
            TestFolder(name: "INBOX", attributes: ["\\HasNoChildren"], mails: [Self.receipt(1, "2026-11-04", brand: "Quillwave", amount: "9.99")]),
            TestFolder(name: "Entr&AOk-es", mails: [Self.receipt(1, "2026-11-05", brand: "Brambleport", amount: "4.50")]),
            TestFolder(name: "Corbeille"), TestFolder(name: "Rubbish", attributes: ["\\Trash"]), TestFolder(name: "Unwanted", attributes: ["\\Junk"]),
            TestFolder(name: "Unsent", attributes: ["\\Drafts"]), TestFolder(name: "Projects", attributes: ["\\Noselect", "\\HasChildren"]),
        ]
        let server = try Self.serve(.init(folders: folders))
        defer { server.shutdown() }
        let plan = try await Self.prepare([server])
        defer { Task { await plan.close() } }
        #expect(Set(plan.searches.map(\.folder.label)) == ["INBOX", "Entrées"])
        let ids = try await Self.listAll(plan, Self.index(plan, month: "2026-11", folder: "Entrées")).ids
        #expect(ids.count == 1)
        #expect(server.commands.contains("EXAMINE \"Entr&AOk-es\"") || server.commands.contains("EXAMINE Entr&AOk-es"))
        let (message, _) = try await plan.source.message(ids[0], false)
        #expect(message.body.contains("Brambleport"))
    }

    @Test func aMessageInTwoFoldersIsReadOnce() async throws {
        let shared = Self.receipt(11, "2026-11-04", brand: "Quillwave", amount: "9.99", messageID: "<shared-1@quillwave.example>")
        var withoutID = Self.receipt(12, "2026-11-06", brand: "Brambleport", amount: "4.50")
        withoutID.messageID = nil
        var copy = shared, copyWithoutID = withoutID
        copy.uid = 801
        copyWithoutID.uid = 802
        let server = try Self.serve(.init(folders: [TestFolder(name: "INBOX", mails: [shared, withoutID]),
                                                    TestFolder(name: "Receipts", uidValidity: 9, mails: [copy, copyWithoutID])]))
        defer { server.shutdown() }
        let plan = try await Self.prepare([server])
        defer { Task { await plan.close() } }
        let inbox = try await Self.listAll(plan, Self.index(plan, month: "2026-11", folder: "INBOX")).ids
        let receipts = try await Self.listAll(plan, Self.index(plan, month: "2026-11", folder: "Receipts")).ids
        #expect(inbox.count == 2 && Set(inbox) == Set(receipts))
        #expect(inbox.contains("shared-1@quillwave.example") && inbox.contains { $0.hasPrefix("nomsgid-") })

        // A whole scan reads each of them once, batched in a single BODYSTRUCTURE round-trip,
        // without ever fetching the duplicate UIDs (801, 802) in Receipts.
        let scan = try await Self.scan(plan)
        #expect(scan.found == 2 && scan.fullReads == 2)
        let bodyFetches = server.commands.filter { $0.hasPrefix("UID FETCH") && $0.contains("BODYSTRUCTURE") }
        #expect(bodyFetches.count == 1)
        #expect(bodyFetches.allSatisfy { !$0.contains("801") && !$0.contains("802") })
    }

    // MARK: Gmail

    static func gmailFolders(_ mails: [TestMail]) -> [TestFolder] {
        [TestFolder(name: "INBOX"), TestFolder(name: "[Gmail]", attributes: ["\\Noselect", "\\HasChildren"]),
         TestFolder(name: "[Gmail]/Tutti i messaggi", attributes: ["\\All", "\\HasNoChildren"], mails: mails),
         TestFolder(name: "[Gmail]/Cestino", attributes: ["\\Trash"]), TestFolder(name: "[Gmail]/Posta inviata", attributes: ["\\Sent"])]
    }

    static func gmailMails() -> [TestMail] {
        var order = TestMail(uid: 30, date: day("2026-11-08"), messageID: "<o30@brambleport.example>", fromName: "Brambleport",
                             from: "hello@brambleport.example", subject: "Thanks for joining Brambleport", body: .text("plain", "Plan: Brambleport Monthly"))
        order.narrowed = true
        var paid = receipt(31, "2026-11-09", brand: "Quillwave", amount: "9.99")
        paid.narrowed = true
        return [order, paid, receipt(32, "2026-11-10", brand: "Driftlark", amount: "3.00"), newsletter(33, "2026-11-11")]
    }

    @Test func gmailIsNarrowedOnTheServerInAllMailUnderALocalisedName() async throws {
        let server = try Self.serve(.init(capabilities: ["IMAP4rev1", "X-GM-EXT-1", "ESEARCH"], folders: Self.gmailFolders(Self.gmailMails())))
        defer { server.shutdown() }
        let plan = try await Self.prepare([server])
        defer { Task { await plan.close() } }
        #expect(Set(plan.searches.map(\.folder.label)) == ["Tutti i messaggi"])
        #expect(plan.searches.count == 10 && Set(plan.scopes.map(\.logName)) == ["gmailBilling", "gmailEnrolment"])
        #expect(plan.scopes.filter { $0.logName == "gmailEnrolment" }.allSatisfy { $0.readsAllPDFs })
        let billing = try await Self.listAll(plan, Self.index(plan, month: "2026-11", kind: .gmailBilling)).ids
        #expect(Set(billing) == ["o30@brambleport.example", "31.2026-11-09@quillwave.example"])
        let searches = server.commands.filter { $0.hasPrefix("UID SEARCH") }
        #expect(searches.allSatisfy { $0.contains("X-GM-RAW") && $0.contains("RETURN (ALL)") })
        #expect(searches.allSatisfy { $0.contains("-in:sent") })
        #expect(searches.contains { $0.contains("-category:promotions") && $0.contains("-category:social") && $0.contains("-category:forums") })
        #expect(searches.contains { $0.contains("from:") && !$0.contains("-category:promotions") })
    }

    @Test func gmailFallsBackToPlainListingWhenTheServerRefusesNarrowing() async throws {
        let server = try Self.serve(.init(capabilities: ["IMAP4rev1", "X-GM-EXT-1"], folders: Self.gmailFolders(Self.gmailMails()),
                                          rejectGmailRaw: true))
        defer { server.shutdown() }
        let plan = try await Self.prepare([server])
        defer { Task { await plan.close() } }
        let billing = try await Self.listAll(plan, Self.index(plan, month: "2026-11", kind: .gmailBilling)).ids
        // Billing subjects kept on the Mac: both receipts, not the welcome without billing words nor the newsletter.
        #expect(Set(billing) == ["31.2026-11-09@quillwave.example", "32.2026-11-10@driftlark.example"])
        let enrolment = try await Self.listAll(plan, Self.index(plan, month: "2026-11", kind: .gmailEnrolment)).ids
        #expect(enrolment.isEmpty)
        #expect(server.commands.filter { $0.contains("X-GM-RAW") }.count == 1)
    }

    // MARK: Messages

    @Test func messagesAreReadByTheirPartsWhateverTheirShape() async throws {
        let html = "<html><body><table><tr><td><img src=\"cid:logo\"></td></tr><tr><td>Brambleport Plus</td></tr><tr><td>4,50&nbsp;&euro;</td></tr></table></body></html>"
        let big = "<p>" + String(repeating: "Quillwave news. ", count: 75_000) + "</p>"
        let latin = Data("Quittung f=FCr M=E4rz: 7,00 =80".utf8)
        let cyrillic = Data([0xD1, 0xF7, 0xE5, 0xF2, 0x20, 0x31, 0x32]).base64EncodedData()
        let pdf = EmailMIMETests.pdf("Invoice BP-7 Brambleport Plus 4,50 EUR")
        let shapes: [(String, TestPart)] = [
            ("plain", .text("plain", "Total 9,99 € per month")),
            ("html", .text("html", html)),
            ("alternative", .multipart("alternative", [.text("plain", "Brambleport Plus 4,50 €"), .text("html", html)])),
            ("mixed", .multipart("mixed", [.text("plain", "See the attached invoice."), .pdf("invoice-bp-7.pdf", pdf),
                                           .pdf("terms.pdf", pdf), .pdf("photo.png", Data(repeating: 7, count: 2_000), type: "image", subtype: "png")])),
            ("nested", .multipart("mixed", [.multipart("related", [.multipart("alternative", [.encoded("plain", latin, charset: "iso-8859-1", encoding: "quoted-printable"),
                                                                                              .text("html", html)]),
                                                                  .pdf("logo.png", Data(repeating: 1, count: 300), type: "image", subtype: "png")]),
                                            .message(subject: "Forwarded", .encoded("plain", cyrillic, charset: "windows-1251", encoding: "base64"))])),
            ("large", .text("html", big)),
        ]
        let mails = shapes.enumerated().map { index, shape in
            Self.receipt(UInt32(index + 1), "2026-11-0\(index + 1)", brand: "Brambleport", amount: "4.50", messageID: "<\(shape.0)@brambleport.example>", body: shape.1)
        }
        let server = try Self.serve(.init(folders: [TestFolder(name: "INBOX", mails: mails)]))
        defer { server.shutdown() }
        let plan = try await Self.prepare([server])
        defer { Task { await plan.close() } }
        _ = try await Self.listAll(plan, Self.index(plan, month: "2026-11"))
        func read(_ id: String, all: Bool = false) async throws -> BillingMessage { try await plan.source.message(id + "@brambleport.example", all).0 }

        #expect(try await read("plain").body == "Total 9,99 € per month")
        #expect(try await read("html").body == "\u{FFFC}\n\nBrambleport Plus\n\n4,50 €")
        let alternative = try await read("alternative")
        #expect(alternative.body == "\u{FFFC}\n\nBrambleport Plus\n\n4,50 €" && alternative.receiptSections?.count == 2)
        let mixed = try await read("mixed")
        #expect(mixed.pdfCount == 1 && mixed.pdfTexts?.first?.contains("BP-7") == true && mixed.source.isEmpty)
        #expect(try await read("mixed", all: true).pdfCount == 2)
        let nested = try await read("nested")
        #expect(nested.receiptSections?.contains("Quittung für März: 7,00 €") == true)
        #expect(nested.receiptSections?.contains("Счет 12") == true)
        let large = try await read("large")
        #expect(large.body.count < 1_000_001 && large.body.hasPrefix("Quillwave news."))
        // Only text and PDF parts are fetched, always with PEEK, and the large part only in part.
        let bodies = server.commands.filter { $0.contains("BODY") && !$0.contains("BODYSTRUCTURE") }
        #expect(!bodies.isEmpty && bodies.allSatisfy { $0.contains("BODY.PEEK[") })
        #expect(bodies.contains { $0.contains("BODY.PEEK[1]<0.1000000>") })
        #expect(!bodies.contains { $0.contains("BODY.PEEK[4]") }) // the PNG of "mixed"
        #expect(!bodies.contains { $0.contains("BODY.PEEK[1.2]") }) // the logo of "nested"
    }

    @Test func pdfsFollowTheBillingNameRuleTheCountAndTheSizeCap() async throws {
        let pdf = EmailMIMETests.pdf("Invoice QW-9 Quillwave 9,99 EUR")
        let body = TestPart.multipart("mixed", [.text("plain", "Attached."), .pdf("receipt-1.pdf", pdf), .pdf("invoice-2.pdf", pdf),
                                                .pdf("fattura-3.pdf", pdf), .pdf("receipt-4.pdf", pdf), .pdf("brochure.pdf", pdf)])
        let oversized = TestPart.multipart("mixed", [.text("plain", "Attached."),
                                                     .pdf("invoice-big.pdf", Data(repeating: 0x25, count: EmailMIME.maxPDFBytes + 10))])
        let server = try Self.serve(.init(folders: [TestFolder(name: "INBOX", mails: [
            Self.receipt(1, "2026-11-02", brand: "Quillwave", amount: "9.99", messageID: "<many@quillwave.example>", body: body),
            Self.receipt(2, "2026-11-03", brand: "Quillwave", amount: "9.99", messageID: "<big@quillwave.example>", body: oversized),
        ])]))
        defer { server.shutdown() }
        let plan = try await Self.prepare([server])
        defer { Task { await plan.close() } }
        _ = try await Self.listAll(plan, Self.index(plan, month: "2026-11"))
        let many = try await plan.source.message("many@quillwave.example", false).0
        #expect(many.pdfCount == 3 && many.pdfTexts?.allSatisfy { $0.contains("QW-9") } == true)
        let big = try await plan.source.message("big@quillwave.example", false).0
        #expect(big.pdfCount == 0 && big.body == "Attached.")
        #expect(!server.commands.contains { $0.hasPrefix("UID FETCH 2 ") && $0.contains("BODY.PEEK[2]") })
        #expect(!server.commands.contains { $0.contains("BODY.PEEK[6]") }) // brochure.pdf: not a billing name
    }

    @Test func encodedSubjectsSendersAndLiteralsDecode() async throws {
        var encoded = Self.receipt(1, "2026-11-02", brand: "Quillwave", amount: "9.99", messageID: "<enc@lumiere.example>")
        encoded.subject = "=?UTF-8?B?UmljZXZ1dGEgZGkgcGFnYW1lbnRv?= =?ISO-8859-1?Q?_Caf=E9?="
        encoded.fromName = "=?ISO-8859-1?Q?Caf=E9_Lumi=E8re?="
        encoded.from = "billing@lumiere.example"
        var literal = Self.receipt(2, "2026-11-03", brand: "Quillwave", amount: "9.99", messageID: "<lit@brambleport.example>")
        literal.subject = "Rechnung für März – Brambleport"
        literal.subjectAsLiteral = true
        literal.fromName = "Brambleport Zahlungen"
        let server = try Self.serve(.init(folders: [TestFolder(name: "INBOX", mails: [encoded, literal])]))
        defer { server.shutdown() }
        let plan = try await Self.prepare([server])
        defer { Task { await plan.close() } }
        let ids = try await Self.listAll(plan, Self.index(plan, month: "2026-11")).ids
        #expect(Set(ids) == ["enc@lumiere.example", "lit@brambleport.example"])
        let first = try await plan.source.header("enc@lumiere.example")
        #expect(first.subject == "Ricevuta di pagamento Café")
        #expect(first.sender == "Café Lumière <billing@lumiere.example>")
        #expect(try await plan.source.header("lit@brambleport.example").subject == "Rechnung für März – Brambleport")
    }

    @Test func aLargeSearchAnswerIsReadInPieces() async throws {
        let mails = (0..<1_200).map { Self.receipt(UInt32(1_000_000 + $0), "2026-11-12", brand: "Quillwave", amount: "9.99") }
        let server = try Self.serve(.init(folders: [TestFolder(name: "INBOX", mails: mails)], splitLargeResponses: true))
        defer { server.shutdown() }
        let plan = try await Self.prepare([server])
        defer { Task { await plan.close() } }
        let (pages, ids) = try await Self.listAll(plan, Self.index(plan, month: "2026-11"))
        #expect(ids.count == 1_200 && Set(ids).count == 1_200 && pages.count == 12)
        // The over-long answer broke the library's line limit once; the search was split and the link reopened.
        #expect(server.connections >= 2)
        #expect(server.commands.contains { $0.hasPrefix("UID SEARCH") && $0.contains("1:500") })
    }

    // MARK: Errors

    static func signInError(_ change: (inout ScriptedIMAPServer.Script) -> Void, password: String? = nil) async -> EmailError? {
        var script = ScriptedIMAPServer.Script(folders: [TestFolder(name: "INBOX")])
        change(&script)
        guard let server = try? Self.serve(script) else { return nil }
        defer { server.shutdown() }
        do {
            try await EmailImport.checkSignIn(server.account(password: password), timeouts: IMAPTimeouts(connect: .milliseconds(800), command: .milliseconds(800)))
            return nil
        } catch {
            return error as? EmailError
        }
    }

    @Test func signInFailuresMapToTypedErrors() async throws {
        #expect(await Self.signInError({ _ in }) == nil)
        #expect(await Self.signInError({ _ in }, password: "wrong-sample") == .signInRefused(serverText: "Invalid credentials"))
        #expect(await Self.signInError { $0.loginFailure = "NO [ALERT] Application-specific password required: https://support.example.com/apppasswords" }
            == .appPasswordRequired(serverText: "Application-specific password required: https://support.example.com/apppasswords"))
        #expect(await Self.signInError { $0.loginFailure = "NO [ALERT] Please log in via your web browser: https://support.example.com/web" }
            == .passwordSignInNotAllowed(serverText: "Please log in via your web browser: https://support.example.com/web"))
        #expect(await Self.signInError { $0.loginFailure = "NO [AUTHORIZATIONFAILED] Not allowed for this account" }
            == .passwordSignInNotAllowed(serverText: "Not allowed for this account"))
        #expect(await Self.signInError { $0.loginFailure = "NO [UNAVAILABLE] Maintenance" } == .serverUnavailable(serverText: "Maintenance"))
        #expect(await Self.signInError { $0.capabilities = ["IMAP4rev1", "LOGINDISABLED"] } == .passwordSignInNotAllowed(serverText: nil))
        #expect(await Self.signInError { $0.greeting = "* BYE Too many connections from your address" }
            == .serverUnavailable(serverText: "Too many connections from your address"))
        #expect(await Self.signInError { $0.garbage = "HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\n\r\n" } == .unexpectedServer)
    }

    @Test func aFirstConnectionThatFailsIsNotRetried() async throws {
        let server = try Self.serve(.init(silent: true))
        defer { server.shutdown() }
        let started = ContinuousClock.now
        do {
            try await EmailImport.checkSignIn(server.account(), timeouts: IMAPTimeouts(connect: .milliseconds(800), command: .milliseconds(800)))
            Issue.record("A silent server signed in")
        } catch let error as EmailError {
            #expect(error == .timedOut)
        }
        // One connect timeout, not two.
        #expect(ContinuousClock.now - started < .milliseconds(1_500))
        #expect(server.connections == 1)
    }

    /// Whether this machine lets tests listen on loopback TCP (a sandbox may not).
    nonisolated static let loopbackAvailable: Bool = {
        guard let server = try? UntrustedTLSServer() else { return false }
        server.shutdown()
        return true
    }()

    static let loopbackReason: Comment = "Needs a loopback TCP listener on 127.0.0.1, which this environment refused"

    static func loopbackAccount(port: Int) -> EmailAccount {
        EmailAccount(host: "localhost", port: port, username: "ada.rowe@example.com", password: password, address: "ada.rowe@example.com")
    }

    @Test(.enabled(if: IMAPReaderTests.loopbackAvailable, IMAPReaderTests.loopbackReason))
    func anUntrustedCertificateIsRefused() async throws {
        let tls = try UntrustedTLSServer()
        defer { tls.shutdown() }
        do {
            try await EmailImport.checkSignIn(Self.loopbackAccount(port: tls.port), timeouts: Self.quick)
            Issue.record("A self-signed certificate was accepted")
        } catch let error as EmailError {
            #expect(error == .certificateNotTrusted)
        }
    }

    @Test(.enabled(if: IMAPReaderTests.loopbackAvailable, IMAPReaderTests.loopbackReason))
    func aClosedPortCannotBeReached() async throws {
        let tls = try UntrustedTLSServer()
        let port = tls.port
        tls.shutdown()
        do {
            try await EmailImport.checkSignIn(Self.loopbackAccount(port: port), timeouts: Self.quick)
            Issue.record("A closed port answered")
        } catch let error as EmailError {
            #expect(error == .couldNotConnect)
        }
    }

    @Test func aDroppedConnectionIsReopenedOnce() async throws {
        let mails = [Self.receipt(1, "2026-11-04", brand: "Quillwave", amount: "9.99")]
        let once = try Self.serve(.init(folders: [TestFolder(name: "INBOX", mails: mails)], dropFirstConnectionAfter: 4))
        defer { once.shutdown() }
        let plan = try await Self.prepare([once])
        defer { Task { await plan.close() } }
        #expect(try await Self.listAll(plan, Self.index(plan, month: "2026-11")).ids.count == 1)
        #expect(once.connections == 2)

        let always = try Self.serve(.init(folders: [TestFolder(name: "INBOX", mails: mails)], dropEveryConnectionAfter: 3))
        defer { always.shutdown() }
        let broken = try await Self.prepare([always])
        defer { Task { await broken.close() } }
        await #expect(throws: EmailError.connectionLost) { try await Self.listAll(broken, Self.index(broken, month: "2026-11")) }
        #expect(!broken.source.isMessageLevel(EmailError.connectionLost))
        #expect(broken.source.isMessageLevel(EmailError.messageUnavailable))
    }

    @Test func cancellingAScanStopsAStalledCommandPromptly() async throws {
        let server = try Self.serve(.init(folders: [TestFolder(name: "INBOX", mails: [Self.receipt(1, "2026-11-04", brand: "Quillwave", amount: "9.99")])],
                                          stallOn: "UID SEARCH"))
        defer { server.shutdown() }
        let plan = try await EmailImport.prepare(accounts: [server.account()], now: Self.now, calendar: Self.calendar, timeouts: .standard)
        let index = Self.index(plan, month: "2026-11")
        let task = Task { try await plan.source.list(index, nil) }
        try await Task.sleep(for: .milliseconds(300))
        let started = ContinuousClock.now
        task.cancel()
        let result = await task.result
        #expect(ContinuousClock.now - started < .seconds(2))
        #expect(throws: (any Error).self) { try result.get() }
        await plan.close()
    }

    // MARK: Whole scan

    static func evidence(_ message: BillingMessage, _ date: Date, _ id: String) -> [MailEvidence] {
        let fields = Dictionary(message.body.split(separator: "\n").compactMap { line -> (String, String)? in
            let pair = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            return pair.count == 2 ? (pair[0], pair[1]) : nil
        }, uniquingKeysWith: { first, _ in first })
        guard let brand = fields["Brand"], let amount = fields["Amount"].flatMap({ Decimal(string: $0) }) else { return [] }
        return [MailEvidence(messageID: id, date: date, channel: MerchantResolver.channel(forSender: message.sender),
                             merchant: MerchantResolver.identity(named: brand, sender: message.sender), product: "\(brand) Plus",
                             kind: .charge, amount: amount, currency: "EUR", statedCycle: .monthly,
                             subject: message.subject, sender: message.sender)]
    }

    static func scan(_ plan: EmailScanPlan) async throws -> MailScan {
        let scan = MailScan(scopes: plan.scopes, asOf: now)
        var source = plan.source
        source.extract = { message, date, id in Self.evidence(message, date, id) }
        source.extractCompletion = nil
        source.extractionStats = { nil }
        try await scan.run(using: source)
        return scan
    }

    @Test func eachListedMessageKeepsTheAccountThatListedItFirst() async throws {
        // The same Message-ID in both accounts: newer in the second, so its listing comes first;
        // and in the same month in both, where the first account's listing comes first.
        let first = try Self.serve(.init(folders: [TestFolder(name: "INBOX", mails: [
            Self.receipt(1, "2026-10-05", brand: "Quillwave", amount: "9.99", messageID: "<shared-new@quillwave.example>"),
            Self.receipt(2, "2026-09-05", brand: "Quillwave", amount: "9.99", messageID: "<shared-month@quillwave.example>"),
            Self.receipt(3, "2026-08-05", brand: "Quillwave", amount: "9.99", messageID: "<own-first@quillwave.example>"),
        ])]))
        defer { first.shutdown() }
        let second = try Self.serve(.init(username: "ada.work@example.org", folders: [TestFolder(name: "INBOX", mails: [
            Self.receipt(1, "2026-11-05", brand: "Quillwave", amount: "9.99", messageID: "<shared-new@quillwave.example>"),
            Self.receipt(2, "2026-09-07", brand: "Quillwave", amount: "9.99", messageID: "<shared-month@quillwave.example>"),
            Self.receipt(3, "2026-08-07", brand: "Brambleport", amount: "4.50", messageID: "<own-second@brambleport.example>"),
        ])]))
        defer { second.shutdown() }
        let plan = try await Self.prepare([first, second])
        defer { Task { await plan.close() } }
        var listed = [String]()
        for index in plan.searches.indices { listed += try await Self.listAll(plan, index).ids }
        #expect(Set(listed) == ["shared-new@quillwave.example", "shared-month@quillwave.example",
                                "own-first@quillwave.example", "own-second@brambleport.example"])
        #expect(plan.messageAccount("shared-new@quillwave.example") == 1)
        #expect(plan.messageAccount("shared-month@quillwave.example") == 0)
        #expect(plan.messageAccount("own-first@quillwave.example") == 0)
        #expect(plan.messageAccount("own-second@brambleport.example") == 1)
        #expect(plan.messageAccount("never-listed@mail.example") == nil)
    }

    @Test func aMessageInTwoAccountsIsCreditedToGmailWhenOneIsGmail() async throws {
        // The same Message-ID in an ordinary account and in a Gmail one. Whichever lists it
        // first, the Gmail account is the one it can be opened in.
        let gmail = ["IMAP4rev1", "X-GM-EXT-1"]
        let plain = try Self.serve(.init(folders: [TestFolder(name: "INBOX", mails: [
            Self.receipt(1, "2026-09-05", brand: "Quillwave", amount: "9.99", messageID: "<plain-lists-first@quillwave.example>"),
            Self.receipt(2, "2026-10-05", brand: "Quillwave", amount: "9.99", messageID: "<gmail-lists-first@quillwave.example>"),
            Self.receipt(3, "2026-08-05", brand: "Quillwave", amount: "9.99", messageID: "<only-plain@quillwave.example>"),
        ])]))
        defer { plain.shutdown() }
        let google = try Self.serve(.init(capabilities: gmail, username: "ada.work@example.org",
                                          folders: [TestFolder(name: "INBOX", mails: [
            Self.receipt(1, "2026-09-07", brand: "Quillwave", amount: "9.99", messageID: "<plain-lists-first@quillwave.example>"),
            Self.receipt(2, "2026-11-05", brand: "Quillwave", amount: "9.99", messageID: "<gmail-lists-first@quillwave.example>"),
        ])]))
        defer { google.shutdown() }
        let plan = try await Self.prepare([plain, google])
        defer { Task { await plan.close() } }
        for index in plan.searches.indices { _ = try await Self.listAll(plan, index) }
        #expect(plan.messageAccount("plain-lists-first@quillwave.example") == 1)
        #expect(plan.messageAccount("gmail-lists-first@quillwave.example") == 1)
        #expect(plan.messageAccount("only-plain@quillwave.example") == 0)
    }

    @Test func aScanRecordsWhichAccountEachEmailInTheResultsCameFrom() async throws {
        let months = ["2026-04", "2026-05", "2026-06", "2026-07", "2026-08", "2026-09", "2026-10", "2026-11"]
        let quillwave = months.enumerated().map { Self.receipt(UInt32(100 + $0.offset), $0.element + "-05", brand: "Quillwave", amount: "9.99") }
        let brambleport = months.enumerated().map { Self.receipt(UInt32(200 + $0.offset), $0.element + "-17", brand: "Brambleport", amount: "4.50") }
        let first = try Self.serve(.init(folders: [TestFolder(name: "INBOX", mails: quillwave)]))
        defer { first.shutdown() }
        let second = try Self.serve(.init(username: "ada.work@example.org", folders: [TestFolder(name: "INBOX", mails: brambleport)]))
        defer { second.shutdown() }
        let finder = MailFinder()
        finder.reportDirectory = nil
        finder.emailPreparer = { accounts, _ in
            let plan = try await EmailImport.prepareNamingAccount(accounts: accounts, now: Self.now, calendar: Self.calendar,
                                                                  timeouts: Self.quick)
            var source = plan.source
            source.extract = { message, date, id in Self.evidence(message, date, id) }
            source.extractCompletion = nil
            source.extractionStats = { nil }
            return EmailScanPlan(window: plan.window, searches: plan.searches, scopes: plan.scopes, source: source,
                                 sessions: plan.sessions, messageAccount: plan.messageAccount)
        }
        finder.startEmail([first.account(), second.account()])
        for _ in 0..<500 where finder.phase != .finished && finder.phase != .incomplete {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(finder.phase == .finished)
        #expect(Set(finder.candidates.map(\.merchant.name)) == ["Quillwave", "Brambleport"])
        let evidence = finder.candidates.flatMap(\.evidence)
        #expect(!evidence.isEmpty)
        for item in evidence {
            #expect(finder.messageAccounts[item.messageID] == (item.merchant.name == "Quillwave" ? 0 : 1), "\(item.messageID)")
        }
        #expect(finder.messageAccounts.count == Set(evidence.map(\.messageID)).count)
        let stored = try #require(finder.storedResults(endedAt: Self.now, added: [:], unseen: false))
        #expect(stored.messageAccounts == finder.messageAccounts)
        #expect(stored.counts.accounts == ["ada.rowe@example.com", "ada.work@example.org"])
        // Each opens in its own account once both are Gmail (here by their saved provider).
        let saved = stored.counts.accounts.map {
            SavedEmailAccount(address: $0, providerID: .googleWorkspace, host: "imap.gmail.com", port: 993, userName: $0,
                              added: Self.now, lastRead: nil)
        }
        let links = MailFinderPresentation.gmailLinks(addresses: finder.scanAccounts.map(\.account.name),
                                                      messageAccounts: finder.messageAccounts, saved: saved)
        for item in evidence {
            let expected = item.merchant.name == "Quillwave" ? "ada.rowe@example.com" : "ada.work@example.org"
            #expect(MailFinderPresentation.gmailAccount(for: item.messageID, in: links) == expected)
        }
    }

    @Test func aScanOfTwoAccountsEndsInLedgerCandidates() async throws {
        let months = ["2026-04", "2026-05", "2026-06", "2026-07", "2026-08", "2026-09", "2026-10", "2026-11"]
        let quillwave = months.enumerated().map { Self.receipt(UInt32(100 + $0.offset), $0.element + "-05", brand: "Quillwave", amount: "9.99") }
        let noise = (0..<6).map { Self.newsletter(UInt32(300 + $0), "2026-1\($0 % 2)-1\($0)") }
        var brambleport = months.enumerated().map { Self.receipt(UInt32(200 + $0.offset), $0.element + "-17", brand: "Brambleport", amount: "4.50") }
        brambleport = brambleport.map { mail in
            var html = mail
            html.body = .multipart("alternative", [.encoded("plain", Data("Brand: Brambleport\r\nAmount: 4.50\r\nGr=C3=BC=C3=9Fe".utf8), charset: "utf-8", encoding: "quoted-printable"),
                                                   .text("html", "<p>Brand: Brambleport</p><p>Amount: 4.50</p>")])
            return html
        }
        let first = try Self.serve(.init(folders: [TestFolder(name: "INBOX", mails: quillwave + noise)]))
        defer { first.shutdown() }
        let second = try Self.serve(.init(username: "ada.work@example.org", folders: [TestFolder(name: "INBOX", mails: brambleport),
                                                                                      TestFolder(name: "Trash", attributes: ["\\Trash"], mails: [Self.receipt(900, "2026-11-20", brand: "Driftlark", amount: "1.00")])]))
        defer { second.shutdown() }
        let plan = try await Self.prepare([first, second])
        defer { Task { await plan.close() } }
        #expect(plan.source.owners.map(\.address) == ["ada.rowe@example.com", "ada.work@example.org"])
        #expect(plan.source.sourceURL("anything") == nil)
        // Newest period first across both accounts.
        #expect(plan.searches.prefix(2).map(\.account) == [0, 1])
        #expect(plan.scopes[0].label.hasPrefix("December 2026 in ada.rowe@example.com"))

        let scan = try await Self.scan(plan)
        #expect(Set(scan.result.candidates.map(\.merchant.name)) == ["Quillwave", "Brambleport"])
        #expect(scan.result.candidates.allSatisfy { $0.evidence.count == 8 })

        // Read only: every command is on the allow-list, bodies are peeked, nothing is selected or changed.
        let verbs: Set<String> = ["CAPABILITY", "LOGIN", "LIST", "EXAMINE", "UID SEARCH", "UID FETCH", "LOGOUT", "NOOP"]
        for command in first.commands + second.commands {
            #expect(verbs.contains { command == $0 || command.hasPrefix($0 + " ") }, "\(command)")
        }
        let fetches = (first.commands + second.commands).filter { $0.hasPrefix("UID FETCH") }
        #expect(fetches.allSatisfy { !$0.contains("BODY[") && !$0.contains("RFC822 ") && !$0.contains("RFC822)") && !$0.contains("RFC822.TEXT") })
        #expect(!second.commands.contains { $0.contains("Trash") })

        // The password is in no report.
        let report = MailScanReport(scan: scan, source: "imap", outcome: "complete", quotaUnits: nil, modelAvailable: false, createdAt: Self.now)
        let json = String(decoding: try MailScanReport.encoder().encode(report), as: UTF8.self)
        #expect(!json.contains(Self.password) && !json.contains("Tr0ub4dor"))
    }

    @Test func thePasswordStaysOutOfErrors() async throws {
        let echoed = await Self.signInError { $0.loginFailure = "NO [AUTHENTICATIONFAILED] Password \(Self.password) is wrong" }
        let error = try #require(echoed)
        for text in [String(describing: error), String(reflecting: error), error.localizedDescription, "\(error)"] {
            #expect(!text.contains("Tr0ub4dor"))
        }
    }

    @Test func diveListsOneSendersOlderMail() async throws {
        let mails = [Self.receipt(1, "2025-03-05", brand: "Quillwave", amount: "9.99"), Self.receipt(2, "2025-04-05", brand: "Quillwave", amount: "9.99"),
                     Self.receipt(3, "2025-04-07", brand: "Brambleport", amount: "4.50")]
        let server = try Self.serve(.init(folders: [TestFolder(name: "INBOX", mails: mails), TestFolder(name: "Archive", attributes: ["\\Archive"])]))
        defer { server.shutdown() }
        let plan = try await Self.prepare([server])
        defer { Task { await plan.close() } }
        let listOlder = try #require(plan.source.listOlder)
        let period = DateInterval(start: Self.day("2025-03-01"), end: Self.day("2025-05-01"))
        var ids = [String]()
        var token: String?
        repeat {
            let page = try await listOlder("billing@quillwave.example", period, token)
            ids += page.ids
            token = page.nextToken
        } while token != nil
        #expect(ids.count == 2)
        #expect(server.commands.contains { $0.hasPrefix("UID SEARCH") && $0.contains("FROM") && $0.contains("billing@quillwave.example") })
        #expect(try await listOlder("not an address\" OR ALL", period, nil).ids.isEmpty)
        // Punycode IDN TLD is accepted (not rejected as malformed).
        let punycode = try await listOlder("billing@shop.xn--p1ai", period, nil)
        #expect(punycode.ids.isEmpty)
        #expect(server.commands.contains { $0.hasPrefix("UID SEARCH") && $0.contains("billing@shop.xn--p1ai") })
    }

    @Test func hostileExtendedSearchRangeIsRejectedWithoutOOM() async throws {
        let server = try Self.serve(.init(
            capabilities: ["IMAP4rev1", "ESEARCH"],
            folders: [TestFolder(name: "INBOX", mails: [Self.receipt(1, "2026-11-04", brand: "Quillwave", amount: "9.99")])],
            rawSearchResponse: "* ESEARCH (TAG \"{TAG}\") UID ALL 1:4294967295"
        ))
        defer { server.shutdown() }
        let session = IMAPAccountSession(account: server.account(), timeouts: Self.quick)
        defer { Task { await session.close() } }
        let inbox = try #require(try await session.folders().first)
        let range = Self.day("2026-11-01")..<Self.day("2026-11-02")
        await #expect(throws: EmailError.unreadableResponse) {
            _ = try await session.search(inbox, days: range, .all, calendar: Self.calendar)
        }
    }

    @Test func failedExamineClearsPreviouslySelectedFolder() async throws {
        let mail = Self.receipt(1, "2026-11-04", brand: "Quillwave", amount: "9.99")
        let server = try Self.serve(.init(folders: [TestFolder(name: "INBOX", mails: [mail])]))
        defer { server.shutdown() }
        let session = IMAPAccountSession(account: server.account(), timeouts: Self.quick)
        defer { Task { await session.close() } }
        let inbox = try #require(try await session.folders().first)
        let missing = IMAPFolder(name: Array("Ghost".utf8), components: ["Ghost"], attributes: [])

        let first = try await session.status(inbox)
        #expect(first.exists == 1)
        await #expect(throws: EmailError.commandRejected) { _ = try await session.status(missing) }
        // Re-opening INBOX after a failed EXAMINE must re-issue EXAMINE rather than assuming it is still selected.
        let second = try await session.search(inbox, days: Self.day("2026-11-01")..<Self.day("2026-12-01"), .all, calendar: Self.calendar)
        #expect(second.uids == [1])
    }

    @Test func contentHandlesUnsolicitedFlagsAndFailsOnExpungedMessage() async throws {
        let mail = Self.receipt(1, "2026-11-04", brand: "Quillwave", amount: "9.99")
        let unsolicited = try Self.serve(.init(folders: [TestFolder(name: "INBOX", mails: [mail])],
                                               unsolicitedFlagsBeforeBodyStructure: true))
        defer { unsolicited.shutdown() }
        let session1 = IMAPAccountSession(account: unsolicited.account(), timeouts: Self.quick)
        let inbox1 = try #require(try await session1.folders().first)
        let status1 = try await session1.status(inbox1)
        let content = try await session1.content(inbox1, uid: 1, uidValidity: status1.uidValidity, readAllPDFs: false)
        #expect(!content.texts.isEmpty)
        await session1.close()

        let expunged = try Self.serve(.init(folders: [TestFolder(name: "INBOX", mails: [mail])],
                                            expungeBeforeBodyFetch: [1]))
        defer { expunged.shutdown() }
        let session2 = IMAPAccountSession(account: expunged.account(), timeouts: Self.quick)
        let inbox2 = try #require(try await session2.folders().first)
        let status2 = try await session2.status(inbox2)
        await #expect(throws: EmailError.messageUnavailable) {
            _ = try await session2.content(inbox2, uid: 1, uidValidity: status2.uidValidity, readAllPDFs: false)
        }
        await session2.close()
    }

    @Test func batchedContentGroupsStructuresAndPartsAndSkipsExpunged() async throws {
        let m1 = Self.receipt(1, "2026-11-04", brand: "Quillwave", amount: "9.99")
        let m2 = Self.receipt(2, "2026-11-05", brand: "Brambleport", amount: "4.50")
        let m3 = Self.receipt(3, "2026-11-06", brand: "Vanished", amount: "7.00")
        let server = try Self.serve(.init(folders: [TestFolder(name: "INBOX", mails: [m1, m2, m3])],
                                          expungeBeforeBodyFetch: [3]))
        defer { server.shutdown() }
        let session = IMAPAccountSession(account: server.account(), timeouts: Self.quick)
        let inbox = try #require(try await session.folders().first)
        let status = try await session.status(inbox)

        let batch = try await session.contents(inbox, requests: [(1, false), (2, false), (3, false)],
                                               uidValidity: status.uidValidity)
        #expect(Set(batch.keys) == [1, 2])
        #expect(batch[1]?.texts.isEmpty == false && batch[2]?.texts.isEmpty == false)
        // One BODYSTRUCTURE fetch for all 3 UIDs + one grouped BODY.PEEK fetch for the shared section plan.
        let structFetches = server.commands.filter { $0.hasPrefix("UID FETCH") && $0.contains("BODYSTRUCTURE") }
        let bodyFetches = server.commands.filter { $0.hasPrefix("UID FETCH") && $0.contains("BODY.PEEK") }
        #expect(structFetches.count == 1 && bodyFetches.count == 1)
        await session.close()
    }
}
