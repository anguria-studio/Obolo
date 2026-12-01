import Foundation
import FoundationModels
import OboloCore
import PDFKit
import Testing

struct MailPreviewTests {
    @Test func mailReaderRunsUnderCallingAppIdentity() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".scpt")
        defer { try? FileManager.default.removeItem(at: url) }
        let source = """
        use framework "Foundation"
        property calls : 0
        on readmail(argv)
            set my calls to (my calls) + 1
            set pid to current application's NSProcessInfo's processInfo()'s processIdentifier()
            return (item 1 of argv) & "/" & (pid as text) & "/" & (my calls as text)
        end readmail
        """
        let compiler = Process()
        compiler.executableURL = URL(fileURLWithPath: "/usr/bin/osacompile")
        compiler.arguments = ["-o", url.path, "-e", source]
        try compiler.run()
        compiler.waitUntilExit()
        try #require(compiler.terminationStatus == 0)
        let reader = MailReader(scriptURL: url)
        for expected in [1, 2] {
            let reply = try await reader.execute(["synthetic"])
            #expect(String(decoding: reply, as: UTF8.self) == "synthetic/\(ProcessInfo.processInfo.processIdentifier)/\(expected)")
        }
    }

    @Test @MainActor func completedScanDistinguishesSubjectsFromAnalyzedMessages() {
        let finder = MailFinder()
        finder.subjectCount = 31
        finder.checked = 2
        #expect(finder.scanSummary == "31 subjects checked · 2 billing messages analyzed")
        finder.skipped = 1
        #expect(finder.scanSummary == "31 subjects checked · 1 billing message analyzed")
        finder.phase = .scanning
        finder.cancel()
        #expect(finder.phase == .stopped)
    }

    @Test func thirteenCalendarMonthsAreCoveredOnceAcrossDSTAndLeapDay() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Paris"))
        for (year, month, day, firstYear, firstMonth, firstDay) in [
            (2026, 12, 1, 2025, 11, 1), (2025, 3, 31, 2024, 2, 29)
        ] {
            let now = try #require(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12)))
            let expected = try #require(calendar.date(from: DateComponents(year: firstYear, month: firstMonth, day: firstDay)))
            let window = MailScanWindow(now: now, calendar: calendar)
            #expect(window.start == expected)
            #expect(window.months.last?.start == expected)
            #expect(window.months.first?.end == now.addingTimeInterval(1))
            for (newer, older) in zip(window.months, window.months.dropFirst()) {
                #expect(older.end == newer.start)
            }
        }
    }

    @Test func allMailIncludesArchivesAndFallbackAvoidsSpecialFolders() {
        func boxes(_ paths: [[String]]) -> [ScanMailbox] {
            paths.enumerated().map { ScanMailbox(path: $0.element, handle: $0.offset + 1) }
        }
        let inbox = ["INBOX"]
        let archive = ["[Gmail]", "Tutti i messaggi"]
        let flat = ScanMailbox(path: ["[Gmail]/All Mail"], handle: 42)
        #expect(ScanMailbox.select(from: boxes([inbox]) + [flat]) == [flat])
        #expect(ScanMailbox.select(from: boxes([inbox, ["[Gmail]"], archive, ["[Gmail]", "Spam"]])).map(\.path) == [archive])
        #expect(ScanMailbox.select(from: boxes([inbox, ["[Gmail]"], ["Archive"], ["Receipts"], ["Trash"], ["Trash", "2024"]])).map(\.path) == [inbox, ["Archive"], ["Receipts"]])
    }

    @Test func allMatchingSubjectsAreEligibleIncludingOlderReceiptsAndLabelCopies() {
        let inbox = ScanMailbox(path: ["INBOX"], handle: 1)
        let folder = ScanMailbox(path: ["Receipts"], handle: 2)
        let now = Date()
        let rows = (0..<320).map { i in
            BillingCandidate(header: MailHeader(id: String(i), subject: i >= 250 ? "Receipt" : "Hello",
                identity: "message-\(i)", age: Double(i)), mailbox: inbox, date: now.addingTimeInterval(-Double(i)))
        }
        var selector = BillingCandidate.Selector()
        let found = selector.select(rows)
        #expect(found.count == 70)
        #expect(found.first?.header.id == "250")
        #expect(found.last?.header.id == "319")
        let copies = found.map { BillingCandidate(header: $0.header, mailbox: folder, date: $0.date) }
        #expect(selector.select(copies).isEmpty)
    }

    @Test func evidenceAndPrefill() {
        #expect(!MailAnalysis.supportsBilling("Invoice paid. Total €24."))
        #expect(MailAnalysis.supportsBilling("Your subscription renews on Friday."))
        let suggestion = MailSuggestion(name: "Fieldnotes", event: .ongoing,
            excerpt: "Your monthly subscription was charged €4.99.", subject: "Receipt", date: Date())
        #expect(suggestion.prefill.price == Decimal(string: "4.99"))
        #expect(suggestion.prefill.currency == "EUR")
        #expect(suggestion.prefill.cycle == .monthly)
        let change = MailSuggestion(name: "Fieldnotes", event: .ongoing,
            excerpt: "Your monthly plan changes from €5 to €7.", subject: "Changes", date: Date())
        #expect(change.prefill.price == nil)
        #expect(change.prefill.anchorDate == nil)
    }

    @Test func genericPriceSurvivesReviewWhenLatestNoticeOmitsIt() throws {
        let older = Date(timeIntervalSince1970: 1_790_000_000)
        let newer = older.addingTimeInterval(86_400)
        let body = """
        Your Fieldnotes subscription renews soon.
        Thank you for subscribing.
        Billing summary
        Next charge: €12,50 per month.
        """
        let quote = try #require(MailReceiptFacts.recurringQuote(for: "Fieldnotes", in: body))
        var priced = MailSuggestion(name: "Fieldnotes", event: .ongoing, excerpt: "Your Fieldnotes subscription renews soon.",
                                    subject: "Renewal", date: older)
        priced.priceQuote = quote
        let unpriced = MailSuggestion(name: "Fieldnotes", event: .ongoing, excerpt: "Your Fieldnotes subscription is active.",
                                      subject: "Subscription", date: newer)
        let entries = [MailFinding(messageID: "older", suggestion: priced, facts: nil),
                       MailFinding(messageID: "newer", suggestion: unpriced, facts: nil)]
        let seed = try #require(MailProductHistory.group(entries).first?.prefill)
        let template = Subscription(name: "", categoryID: Category.unknown.id, price: 0, currency: "USD", cycle: .monthly)
        let draft = SubscriptionDraft(template, isNew: true, prefill: seed)
        #expect(draft.startingPrice == Decimal(string: "12.50") && draft.currency == "EUR")
        #expect(draft.cycle == .monthly && draft.priceChanges.isEmpty)
        #expect(try #require(draft.subscription()).price == quote.price)
        #expect(MailReceiptFacts.recurringQuote(for: "Fieldnotes", in: body + "\nNext charge: €19 per month.") == nil)
        #expect(MailReceiptFacts.recurringQuote(for: "Fieldnotes", in: "Fieldnotes costs $20 per month.") == nil)

        let receipt = "Receipt #sample-10 Fieldnotes Premium Qty 1 €10.00 Subtotal €10.00 VAT €2.20 Amount paid €12.20"
        let facts = try #require(MailReceiptFacts.extract(in: receipt, subject: "Receipt", sender: "Fieldnotes",
                                                          date: older, expectedName: "Fieldnotes Premium"))
        #expect(facts.recurringPrice == Decimal(string: "12.20") && facts.currency == "EUR")
    }

    @Test func paymentConfirmationAndCancellationInReview() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let when = try #require(calendar.date(from: DateComponents(year: 2026, month: 10, day: 29, hour: 0, minute: 5)))
        let subject = "Orange - Conferma acquisto abbonamento"
        let proof = "Il tuo abbonamento è stato acquistato con successo. Il pagamento di 39,90 € è andato a buon fine."
        func assessed(_ text: String, single: Bool = true) -> MailSuggestion {
            MailAnalysis.assessedSuggestion(name: "Orange", event: .ongoing, excerpt: proof, subject: subject,
                                            text: subject + "\n" + text, date: when, singleService: single)
        }
        let orange = assessed(proof)
        let finding = MailFinding(messageID: "example-payment", suggestion: orange, facts: nil)
        let form = try #require(MailProductHistory.group([finding]).first?.prefill)
        #expect(form.price == Decimal(string: "39.90") && form.currency == "EUR")
        #expect(form.reviewLastPayment && form.cycle == nil && form.priceTimeline.isEmpty)
        let receiptDay = BillingDay(isoDate: "2026-10-29")
        #expect(form.usesPurchaseEmailDate && form.anchorDate == receiptDay)
        let template = Subscription(name: "", categoryID: Category.unknown.id, price: 0, currency: "EUR", cycle: .monthly)
        var draft = SubscriptionDraft(template, isNew: true, prefill: form, calendar: calendar)
        #expect(draft.hasAnchor && draft.subscription()?.anchorDate == receiptDay)
        draft.hasAnchor = false
        #expect(draft.subscription()?.anchorDate == nil)
        #expect(assessed(proof, single: false).paidQuote == nil)
        #expect(assessed(proof + " Una tantum: €3.").paidQuote == nil)

        let cancelled = "Your Example Yearly subscription has been cancelled."
        let event = MailAnalysis.assessedSuggestion(name: "Example Yearly", event: .ongoing, excerpt: cancelled,
                                                    subject: "Plan details", text: cancelled, date: when, singleService: true)
        #expect(event.event == .cancelled && event.prefill.price == nil)
    }

    static func sampleInvoicePDF(_ content: String = "Monthly renewal") throws -> Data {
        let pdf = NSMutableData()
        let consumer = try #require(CGDataConsumer(data: pdf as CFMutableData))
        var bounds = CGRect(x: 0, y: 0, width: 300, height: 100)
        let context = try #require(CGContext(consumer: consumer, mediaBox: &bounds, nil))
        context.beginPDFPage(nil)
        let text = NSAttributedString(string: content, attributes: [.font: NSFont.systemFont(ofSize: 14)])
        context.textPosition = CGPoint(x: 20, y: 40)
        CTLineDraw(CTLineCreateWithAttributedString(text), context)
        context.endPDFPage()
        context.closePDF()
        return pdf as Data
    }

    @Test func billingPDFSelection() throws {
        let pdf = try Self.sampleInvoicePDF()
        let attachment = "--mail\r\nContent-Type: application/pdf; name=invoice.pdf\r\nContent-Transfer-Encoding: base64\r\n\r\n" + pdf.base64EncodedString() + "\r\n--mail--"
        #expect(MailReader.invoiceText(in: attachment).first?.contains("Monthly renewal") == true)
        #expect(MailReader.invoiceText(in: attachment.replacingOccurrences(of: "invoice.pdf", with: "photo.pdf")).isEmpty)
    }

    @Test func claudeReceiptsProduceOneEditableSubscription() async throws {
        let calendar = Calendar(identifier: .gregorian)
        let october = try #require(calendar.date(from: DateComponents(year: 2026, month: 10, day: 29)))
        let november = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 29)))
        let before = BillingMessage(subject: "Your receipt from Anthropic, PBC #9100-1000-0010", sender: "Anthropic <billing@example.test>",
            body: "Receipt #9100-1000-0010 Oct 29–Nov 29, 2026 Max plan - 5x Qty 1 €90.00 Unused time on Claude Pro after 29 Oct Qty 1 -€0.82 Subtotal €89.18 VAT – Italy (22%) €19.62 Total €108.80 Amount paid €108.80",
            source: "")
        let after = BillingMessage(subject: "Your receipt from Anthropic, PBC #9100-1000-0011", sender: "Anthropic <billing@example.test>",
            body: "Receipt #9100-1000-0011 Nov 29–Dec 29, 2026 Claude Max Qty 1 €90.00 Subtotal €90.00 Total excluding tax €90.00 VAT – Italy (22%) €19.80 Total €109.80 Amount paid €109.80 Download receipt (https://example.test/receipt/private-token)",
            source: "")
        let new = try await MailAnalysis.findings(in: after, date: november, messageID: "one")
        let old = try await MailAnalysis.findings(in: before, date: october, messageID: "two")
        let copy = try await MailAnalysis.findings(in: after, date: november, messageID: "copy")
        let groups = MailProductHistory.group(new + old + copy)
        let card = try #require(groups.first)
        #expect(groups.count == 1 && card.findings.count == 2)
        #expect(card.findings.first?.suggestion.date == november)
        #expect(card.findings.last?.facts?.isAdjusted == true)
        #expect(card.findings.last?.facts?.previousPlan?.localizedCaseInsensitiveContains("Pro") == true)
        #expect(card.findings.last?.facts?.amountPaid == Decimal(string: "108.80"))
        #expect(card.findings.allSatisfy { !$0.suggestion.excerpt.contains("private-token") })
        #expect(card.prefill.name?.localizedCaseInsensitiveContains("Max") == true)
        #expect(card.prefill.price == Decimal(string: "109.80"))
        #expect(card.prefill.currency == "EUR" && card.prefill.cycle == .monthly)
        #expect(card.prefill.website?.contains("claude.ai") == true && card.prefill.anchorDate == nil)
        let teamReceipt = BillingMessage(subject: after.subject, sender: after.sender,
            body: after.body + "\nWorkspace ID: team42", source: "")
        let otherReceipt = BillingMessage(subject: after.subject, sender: after.sender,
            body: after.body + "\nWorkspace ID: personal25", source: "")
        let team = try await MailAnalysis.findings(in: teamReceipt, date: november, messageID: "work")
        let personal = try await MailAnalysis.findings(in: otherReceipt, date: november, messageID: "home")
        #expect(MailProductHistory.group(team + personal).count == 2)
        #expect(MailProductHistory.group(old).first?.prefill.price == nil)

        func regular(_ plan: String, _ period: String, _ base: String, _ tax: String,
                     _ total: String, _ month: Int, id: String) async throws -> [MailFinding] {
            let date = try #require(calendar.date(from: DateComponents(year: 2026, month: month, day: 30)))
            let receipt = BillingMessage(subject: "Receipt", sender: after.sender,
                body: "Receipt #\(id) \(period), 2026 \(plan) Qty 1 €\(base) Subtotal €\(base) VAT (22%) €\(tax) Total €\(total) Amount paid €\(total)",
                source: "")
            return try await MailAnalysis.findings(in: receipt, date: date, messageID: id)
        }
        let july = try await regular("Claude Max", "Jul 30–Aug 30", "90.00", "19.80", "109.80", 7, id: "sample-07")
        let august = try await regular("Claude Max", "Aug 30–Sep 30", "90.00", "19.80", "109.80", 8, id: "sample-08")
        let september = try await regular("Claude Pro", "Sep 30–Oct 30", "18.00", "3.96", "21.96", 9, id: "sample-09")
        let all = MailProductHistory.group(new + september + august + old + july + copy)
        let imported = try #require(all.first?.prefill)
        let template = Subscription(name: "", categoryID: Category.unknown.id, price: 0, currency: "USD",
                                    cycle: .monthly, anchorDate: BillingDay(november, calendar: calendar))
        let draft = SubscriptionDraft(template, isNew: true, prefill: imported)
        let saved = try #require(draft.subscription())
        #expect(all.count == 1)
        #expect(draft.startingPrice == Decimal(string: "109.80"))
        #expect(draft.priceChanges.map(\.price) == [Decimal(string: "21.96"), Decimal(string: "109.80")])
        #expect(draft.priceChanges.map(\.date) == ["2026-09-30", "2026-10-29"].compactMap(BillingDay.init(isoDate:)))
        #expect(saved.anchorDate == nil && saved.currentPriceSince == BillingDay(isoDate: "2026-10-29"))
        #expect(saved.price == imported.price && saved.currency == "EUR")
        #expect(saved.priceChanges.first?.effectiveFrom == BillingDay(isoDate: "2026-07-30"))
        #expect(SubscriptionDraft(saved, isNew: false).subscription() == saved)

        // Older receipt emails may show one net plan line and one gross settlement,
        // with a paid-date header and a help footer but no separate VAT breakdown.
        func olderEmail(_ name: String, _ amount: String, _ paid: String, _ period: String,
                        month: Int, extraItem: String = "") async throws -> MailFinding {
            let when = try #require(calendar.date(from: DateComponents(year: 2026, month: month, day: 30)))
            let mail = BillingMessage(subject: "Your receipt from Anthropic, PBC", sender: after.sender,
                body: """
                €\(paid) paid on \(period.components(separatedBy: "–")[0]), 2026
                \(period), 2026 \(name) Qty 1 €\(amount)
                \(extraItem)
                Amount paid €\(paid) Questions? Visit our support site.
                """, source: "")
            return try #require(try await MailAnalysis.findings(in: mail, date: when, messageID: "older-\(month)").first)
        }
        let olderMax = try await olderEmail("Max plan - 5x", "90.00", "109.80", "Aug 30–Sep 30", month: 8)
        let olderPro = try await olderEmail("Claude Pro", "18.00", "21.96", "Sep 30–Oct 30", month: 9)
        #expect(olderPro.facts?.recurringPrice == nil)
        let fromEmails = try #require(MailProductHistory.group([olderMax, olderPro] + old + new).first?.prefill)
        let emailDraft = SubscriptionDraft(template, isNew: true, prefill: fromEmails)
        #expect(emailDraft.priceChanges.map(\.price) == draft.priceChanges.map(\.price))
        #expect(emailDraft.priceChanges.map(\.date) == draft.priceChanges.map(\.date))
        #expect(emailDraft.startingPrice == draft.startingPrice && emailDraft.subscription()?.price == saved.price)

        let mixed = try await olderEmail("Claude Pro", "18.00", "21.96", "Sep 30–Oct 30",
                                         month: 9, extraItem: "Additional storage Qty 1 €3.96")
        #expect(MailProductHistory.group([olderMax, mixed] + old + new).first?.prefill.priceTimeline.isEmpty == true)
    }

    @Test func modelReadsNamedPlansOnReceiptsAndExcludesUsageCredits() async throws {
        guard case .available = SystemLanguageModel.default.availability else { return }
        let receipts = [
            ("Anthropic", "Claude Pro", "Your purchase confirmation"),
            ("Apple", "ChatGPT Plus", "Your purchase from Apple"),
        ]
        for (sender, plan, subject) in receipts {
            let message = BillingMessage(subject: subject, sender: sender,
                body: "Item purchased\n\(plan)\nAmount paid $20.00\nThank you for your payment.", source: "")
            let found = try await MailAnalysis.analyze(message, date: Date())
            let item = try #require(found.first, "Missing plan \(plan)")
            #expect(item.name == plan && item.event == .ongoing)
            #expect(item.excerpt.contains(plan) && item.excerpt.contains("Amount paid"))
        }
        let credits = BillingMessage(subject: "Receipt from OpenAI", sender: "OpenAI",
            body: "One-time purchase of API credits.\nAmount paid $20.00\nInterested in a subscription? Upgrade to ChatGPT Plus.", source: "")
        #expect(try await MailAnalysis.analyze(credits, date: Date()).isEmpty)
    }

    @Test func modelSelectsOriginalEvidence() async throws {
        guard case .available = SystemLanguageModel.default.availability else { return }
        let body = "Your Fieldnotes monthly subscription was charged €4.99 on 12 October."
        let message = BillingMessage(subject: "October receipt", sender: "Fieldnotes", body: body, source: "")
        let results = try await MailAnalysis.analyze(message, date: Date())
        let suggestion = try #require(results.first)
        #expect(suggestion.name == "Fieldnotes")
        #expect(suggestion.excerpt == body)
    }
}
