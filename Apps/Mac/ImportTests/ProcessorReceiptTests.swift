import Foundation
import OboloCore
import Testing
@testable import OboloImport

/// Fail-closed deterministic parsing for Stripe, Paddle, and Lemon Squeezy billing emails.
@Suite struct ProcessorReceiptTests {
    private static let gmtCalendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .gmt
        return cal
    }()

    private func day(_ iso: String) -> Date {
        let parts = iso.split(separator: "-").compactMap { Int($0) }
        return DateComponents(calendar: Self.gmtCalendar, timeZone: .gmt, year: parts[0], month: parts[1], day: parts[2]).date!
    }

    private func msg(subject: String, sender: String, body: String) -> BillingMessage {
        BillingMessage(subject: subject, sender: sender, body: body, source: "")
    }

    // MARK: - Stripe

    @Test func stripePaidReceiptFromStripeDomainExtractsMerchantProductCycleRefAndMethod() throws {
        let m = msg(
            subject: "Your receipt from Anthropic, PBC #2841-9012",
            sender: "Anthropic, PBC <invoice+statements@stripe.com>",
            body: """
            Receipt from Anthropic, PBC
            Receipt #2841-9012
            Amount paid
            $20.00
            Date paid
            Sep 17, 2026
            Payment method
            Visa - 4242
            Summary
            Claude Pro × 1 $20.00
            Sep 17 – Oct 17, 2026
            Total $20.00
            """
        )
        let parsed = try #require(ProcessorReceipt.parse(m, date: day("2026-09-17")))
        #expect(parsed.processor == .stripe)
        #expect(parsed.kind == .charge)
        #expect(parsed.merchant == "Anthropic, PBC")
        #expect(parsed.product == "Claude Pro")
        #expect(parsed.amount == Decimal(string: "20.00"))
        #expect(parsed.currency == "USD")
        #expect(parsed.cycle == .monthly)
        #expect(parsed.reference == "2841-9012")
        #expect(parsed.paymentMethod == "Visa - 4242")
    }

    @Test func stripeDirectDomainReceiptPreservesMerchantDomainInEvidence() async throws {
        let m = msg(
            subject: "Your receipt from Linear #AB1234-0008",
            sender: "Linear <billing@linear.app>",
            body: """
            Receipt from Linear
            Receipt #AB1234-0008
            Amount paid: €16,00
            Date paid: 10 Oct 2026
            Payment method: Mastercard - 8899
            Summary
            Standard Plan (Monthly)
            Powered by Stripe
            """
        )
        let evidence = try await MailExtraction.evidence(in: m, date: day("2026-10-10"), messageID: "<linear-8@linear.app>")
        let item = try #require(evidence.first)
        #expect(item.channel == .direct)
        #expect(item.merchant.name == "Linear")
        #expect(item.merchant.domain == "linear.app")
        #expect(item.kind == .charge)
        #expect(item.amount == Decimal(string: "16.00"))
        #expect(item.currency == "EUR")
        #expect(item.statedCycle == .monthly)
        #expect(item.reference == "AB1234-0008")
    }

    @Test func stripeUpcomingInvoiceRefundFailureAndCancellation() throws {
        let upcoming = msg(
            subject: "Your upcoming invoice from OpenAI",
            sender: "OpenAI <invoice+statements@openai.com>",
            body: """
            Invoice #INV1029-0003
            Amount due: $20.00
            Date due: Oct 25, 2026
            Summary
            ChatGPT Plus
            """
        )
        let up = try #require(ProcessorReceipt.parse(upcoming, date: day("2026-10-18")))
        #expect(up.kind == .upcomingCharge)
        #expect(up.merchant == "OpenAI")
        #expect(up.amount == Decimal(string: "20.00"))
        #expect(up.nextChargeDate == day("2026-10-25"))

        let refund = msg(
            subject: "Your refund from Cursor #CURS99-0002",
            sender: "Cursor <invoice+statements@stripe.com>",
            body: """
            Refund receipt
            Amount refunded: $20.00
            Receipt #CURS99-0002
            """
        )
        let rf = try #require(ProcessorReceipt.parse(refund, date: day("2026-10-20")))
        #expect(rf.kind == .refund)
        #expect(rf.merchant == "Cursor")
        #expect(rf.amount == Decimal(string: "20.00"))

        let failed = msg(
            subject: "Your payment to Vercel failed",
            sender: "Vercel <invoice+statements@stripe.com>",
            body: """
            Invoice #VERC01-0011
            Amount due: $20.00
            Payment method: Visa - 1111
            """
        )
        let fl = try #require(ProcessorReceipt.parse(failed, date: day("2026-10-21")))
        #expect(fl.kind == .paymentFailed)
        #expect(fl.merchant == "Vercel")

        let cancelled = msg(
            subject: "Your subscription with Figma has been canceled",
            sender: "Figma <invoice+statements@stripe.com>",
            body: """
            Your subscription has been canceled. You will have access until Nov 30, 2026.
            """
        )
        let cn = try #require(ProcessorReceipt.parse(cancelled, date: day("2026-11-02")))
        #expect(cn.kind == .cancelled)
        #expect(cn.merchant == "Figma")
        #expect(cn.accessEnds == day("2026-11-30"))
    }

    @Test func stripeFailsClosedOnMarketingOrPriceChanges() {
        let marketing = msg(
            subject: "Introducing Stripe Sessions 2026",
            sender: "Stripe <news@stripe.com>",
            body: "Join us in San Francisco this spring."
        )
        #expect(ProcessorReceipt.parse(marketing, date: day("2026-04-01")) == nil)

        let priceChange = msg(
            subject: "Price change for your Linear subscription",
            sender: "Linear <invoice+statements@stripe.com>",
            body: "Amount due: $24.00"
        )
        #expect(ProcessorReceipt.parse(priceChange, date: day("2026-04-01")) == nil)
    }

    // MARK: - Paddle

    @Test func paddleReceiptExtractsUnderlyingMerchantWhenSubjectOnlySaysPaddle() throws {
        let m = msg(
            subject: "Your receipt from Paddle.com",
            sender: "Paddle <help@paddle.com>",
            body: """
            Thank you for your payment.
            Sold by Paddle.com on behalf of Setapp
            Product: Setapp Monthly
            Order #P9048211
            Total: €9.99
            Billed monthly
            Next billing date: Oct 15, 2026
            Payment method: Apple Pay
            """
        )
        let parsed = try #require(ProcessorReceipt.parse(m, date: day("2026-09-15")))
        #expect(parsed.processor == .paddle)
        #expect(parsed.kind == .charge)
        #expect(parsed.merchant == "Setapp")
        #expect(parsed.product == "Setapp Monthly")
        #expect(parsed.amount == Decimal(string: "9.99"))
        #expect(parsed.currency == "EUR")
        #expect(parsed.cycle == .monthly)
        #expect(parsed.nextChargeDate == day("2026-10-15"))
        #expect(parsed.reference == "P9048211")
        #expect(parsed.paymentMethod == "Apple Pay")
    }

    @Test func paddleCancellationRefundAndFailClosedWithoutMerchant() throws {
        let cancel = msg(
            subject: "Your CleanShot X subscription has been cancelled",
            sender: "Paddle <help@paddle.com>",
            body: "Your subscription will not renew. You keep access until Dec 1, 2026."
        )
        let cn = try #require(ProcessorReceipt.parse(cancel, date: day("2026-11-10")))
        #expect(cn.kind == .cancelled)
        #expect(cn.merchant == "CleanShot X")
        #expect(cn.accessEnds == day("2026-12-01"))

        let refund = msg(
            subject: "Your refund from Raycast",
            sender: "Paddle <billing@paddle.com>",
            body: "Order #P773100\nTotal: $10.00\nYour order has been refunded."
        )
        let rf = try #require(ProcessorReceipt.parse(refund, date: day("2026-11-11")))
        #expect(rf.kind == .refund)
        #expect(rf.merchant == "Raycast")
        #expect(rf.amount == Decimal(string: "10.00"))

        // Never emit "Paddle" as the merchant when no seller or product is named.
        let unknown = msg(
            subject: "Your receipt from Paddle.com",
            sender: "Paddle <help@paddle.com>",
            body: "Thank you for your payment.\nTotal: €9.99"
        )
        #expect(ProcessorReceipt.parse(unknown, date: day("2026-11-12")) == nil)
    }

    // MARK: - Lemon Squeezy

    @Test func lemonSqueezyReceiptAndCancellation() throws {
        let receipt = msg(
            subject: "Your Screen Studio receipt (#LS-98765)",
            sender: "Screen Studio <hello@lemonsqueezy.com>",
            body: """
            Thanks for your order from Screen Studio!
            Order #LS-98765
            Product: Screen Studio Standard
            Total: $29.00
            Billed monthly
            Next billing date: Nov 5, 2026
            """
        )
        let parsed = try #require(ProcessorReceipt.parse(receipt, date: day("2026-10-05")))
        #expect(parsed.processor == .lemonSqueezy)
        #expect(parsed.kind == .charge)
        #expect(parsed.merchant == "Screen Studio")
        #expect(parsed.product == "Screen Studio Standard")
        #expect(parsed.amount == Decimal(string: "29.00"))
        #expect(parsed.currency == "USD")
        #expect(parsed.cycle == .monthly)
        #expect(parsed.nextChargeDate == day("2026-11-05"))
        #expect(parsed.reference == "LS-98765")

        let login = msg(
            subject: "Your magic link to sign in",
            sender: "Lemon Squeezy <hello@lemonsqueezy.com>",
            body: "Click below to sign in to your customer portal."
        )
        #expect(ProcessorReceipt.parse(login, date: day("2026-10-06")) == nil)
    }

    // MARK: - End-to-end Ledger integration

    @Test func paddleReceiptsFormConfirmedSubscriptionWithoutUsingTheModel() async throws {
        var evidence: [MailEvidence] = []
        for (idx, iso) in ["2026-07-15", "2026-08-15", "2026-09-15", "2026-10-15"].enumerated() {
            let m = msg(
                subject: "Your receipt from Paddle.com",
                sender: "Paddle <help@paddle.com>",
                body: """
                Sold by Paddle.com on behalf of Setapp
                Product: Setapp Monthly
                Order #P90482\(idx)
                Total: €9.99
                Billed monthly
                """
            )
            evidence += try await MailExtraction.evidence(in: m, date: day(iso), messageID: "<paddle-\(idx)@paddle.com>")
        }
        let ledger = SubscriptionLedger.build(from: evidence, asOf: day("2026-10-20"))
        let setapp = try #require(ledger.candidates.first)
        #expect(setapp.merchant.name == "Setapp")
        #expect(setapp.confidence == .confirmed)
        #expect(setapp.cycle == .monthly)
        #expect(setapp.price == Decimal(string: "9.99"))
        #expect(setapp.currency == "EUR")
    }

    // MARK: - Real-world HTML & plain-text template layouts (anonymized)

    @Test func paddleParenthesizedViaSenderAndIconOnlyPaymentMethod() throws {
        // Matches real Paddle HTML receipts flattened by EmailMIME.htmlText:
        // "(via Paddle.com)" in From display name, U+FFFC image placeholders under Payment Method,
        // and ordinal Receipt Date ("4th December 2022").
        let m = msg(
            subject: "Your GeoGuessr Pro Monthly subscription transaction receipt",
            sender: "\"Geoguessr (via Paddle.com)\" <help@paddle.com>",
            body: """
            Your GeoGuessr Pro Monthly subscription transaction receipt
            Receipt # 10000001-20000002
            Amount Paid
            €2.99
            Receipt Date
            4th December 2022
            Payment Method
            \u{FFFC}
            \u{FFFC}
            GeoGuessr Pro Monthly
            €2.49
            VAT (20%)
            €0.50
            Amount Paid
            €2.99
            View Receipt
            The €2.99 payment will appear on your bank/card statement as:
            PAYPAL *PADDLE.NET
            Paddle.com Market Ltd
            """
        )
        let parsed = try #require(ProcessorReceipt.parse(m, date: day("2022-12-04")))
        #expect(parsed.processor == .paddle)
        #expect(parsed.kind == .charge)
        #expect(parsed.merchant == "Geoguessr")
        #expect(parsed.amount == Decimal(string: "2.99"))
        #expect(parsed.currency == "EUR")
        #expect(parsed.cycle == .monthly)
        #expect(parsed.reference == "10000001-20000002")
        // Must not treat the next line ("GeoGuessr Pro Monthly") as the payment method.
        #expect(parsed.paymentMethod == nil)
    }

    @Test func stripeModernOneOffReceiptHandlesHtmlAndSingleLinePlainTextWithoutCreatingSubscription() async throws {
        // 1. HTML-flattened 2026 Stripe template with inline card suffix, 1-day period, and FX line.
        let htmlBody = """
        Receipt from ExampleCloud.dev
        US$22.61
        Paid on 3 November 2026 with \u{FFFC} - 4242
        \u{FFFC}
        Receipt #1001-2002
        3 Nov–4 Nov 2026
        Daily
        Qty 1
        US$19.00
        Subtotal
        US$19.00
        Total excluding tax
        US$19.00
        VAT (19%)
        US$3.61
        (€3.22)
        Total
        US$22.61
        Amount paid
        US$22.61
        Charged €21.00 using 1 USD = 0.9290 EUR (includes 4% conversion fee)
        """
        let htmlMsg = msg(
            subject: "Your receipt from ExampleCloud.dev #1001-2002",
            sender: "\"ExampleCloud.dev\" <invoice+statements+acct_1Example@stripe.com>",
            body: htmlBody
        )
        let parsedHTML = try #require(ProcessorReceipt.parse(htmlMsg, date: day("2026-11-03")))
        #expect(parsedHTML.processor == .stripe)
        #expect(parsedHTML.kind == .charge)
        #expect(parsedHTML.merchant == "ExampleCloud.dev")
        #expect(parsedHTML.amount == Decimal(string: "22.61"))
        #expect(parsedHTML.currency == "USD")
        #expect(parsedHTML.cycle == nil)
        #expect(parsedHTML.reference == "1001-2002")
        #expect(parsedHTML.paymentMethod == "Card •••• 4242")

        // 2. Single-line text/plain Stripe template where "Amount paid US$22.61" is mid-line.
        let plainBody = """
        ExampleCloud.dev
        Receipt from ExampleCloud.dev US$22.61 Paid on 3 November 2026 with - 4242
        Receipt #1001-2002 3 Nov–4 Nov 2026 Daily Qty 1 US$19.00 Subtotal US$19.00 Total US$22.61 Amount paid US$22.61 Charged €21.00 using 1 USD = 0.9290 EUR
        """
        let plainMsg = msg(
            subject: "Your receipt from ExampleCloud.dev #1001-2002",
            sender: "\"ExampleCloud.dev\" <invoice+statements+acct_1Example@stripe.com>",
            body: plainBody
        )
        let parsedPlain = try #require(ProcessorReceipt.parse(plainMsg, date: day("2026-11-03")))
        #expect(parsedPlain.amount == Decimal(string: "22.61"))
        #expect(parsedPlain.currency == "USD")
        #expect(parsedPlain.cycle == nil)
        #expect(parsedPlain.paymentMethod == "Card •••• 4242")

        // 3. A single one-off Stripe receipt must not produce a subscription candidate.
        let evidence = try await MailExtraction.evidence(in: htmlMsg, date: day("2026-11-03"), messageID: "<stripe-oneoff@stripe.com>")
        let ledger = SubscriptionLedger.build(from: evidence, asOf: day("2026-11-10"))
        #expect(ledger.candidates.isEmpty)
    }

    // MARK: - Cross-currency & brand-alias reconciliation

    @Test func usdEmailAndEurBankStatementReconcileAcrossBrandAliasesRegardlessOfOrder() throws {
        let mailDates = ["2026-07-25", "2026-08-25", "2026-09-25", "2026-10-25"]
        let bankDates = ["2026-07-26", "2026-08-27", "2026-09-26", "2026-10-26"]
        let bankEURs = ["18.42", "18.19", "18.64", "18.31"]

        let openAIMails = mailDates.enumerated().map { idx, iso in
            MailEvidence(
                messageID: "<openai-\(idx)@openai.com>",
                date: day(iso),
                channel: .direct,
                merchant: MerchantResolver.identity(named: "OpenAI", sender: "OpenAI <invoice+statements@openai.com>"),
                product: "ChatGPT Plus",
                kind: .charge,
                amount: Decimal(string: "20.00"),
                currency: "USD",
                statedCycle: .monthly,
                subject: "Your receipt from OpenAI #OA-\(idx)",
                sender: "OpenAI <invoice+statements@openai.com>"
            )
        }
        let chatGPTCSV = zip(bankDates, bankEURs).enumerated().map { idx, pair -> MailEvidence in
            var item = MailEvidence(
                messageID: "file:revolut-csv#\(idx + 2)",
                date: day(pair.0),
                channel: .direct,
                merchant: MerchantIdentity(name: "ChatGPT", key: "chatgpt", domain: "chatgpt.com"),
                kind: .charge,
                amount: Decimal(string: pair.1),
                currency: "EUR",
                subject: "OPENAI *CHATGPT SUBSCR",
                sender: ""
            )
            item.file = FileSource(name: "revolut.csv", kind: .csv, row: idx + 2)
            return item
        }

        // Mail first, then CSV — and CSV first, then Mail — must yield the exact same USD subscription.
        for combined in [openAIMails + chatGPTCSV, chatGPTCSV + openAIMails] {
            let ledger = SubscriptionLedger.build(from: combined, asOf: day("2026-11-01"))
            #expect(ledger.candidates.count == 1)
            let sub = try #require(ledger.candidates.first)
            #expect(sub.confidence == .confirmed)
            #expect(sub.cycle == .monthly)
            #expect(sub.price == Decimal(string: "20.00"))
            #expect(sub.currency == "USD")
            #expect(!sub.priceVaries)
            #expect(sub.evidence.count == 8)
        }
    }

    @Test func crossCurrencyReconciliationWorksForPDFAndPayPalAndRejectsMismatchedTiers() throws {
        // 1. USD email + EUR PDF (proves reconciliation is source-agnostic, not CSV-only).
        let claudeMails = ["2026-07-10", "2026-08-10", "2026-09-10", "2026-10-10"].enumerated().map { idx, iso in
            MailEvidence(
                messageID: "<anthropic-\(idx)@anthropic.com>",
                date: day(iso),
                channel: .processor,
                merchant: MerchantResolver.identity(named: "Anthropic, PBC", sender: "Anthropic, PBC <invoice+statements@stripe.com>"),
                product: "Claude Pro",
                kind: .charge,
                amount: Decimal(string: "20.00"),
                currency: "USD",
                statedCycle: .monthly,
                subject: "Your receipt from Anthropic, PBC",
                sender: "Anthropic, PBC <invoice+statements@stripe.com>"
            )
        }
        let claudePDFs = ["2026-07-11", "2026-08-11", "2026-09-11", "2026-10-11"].enumerated().map { idx, iso -> MailEvidence in
            var item = MailEvidence(
                messageID: "file:statement-pdf-\(idx)",
                date: day(iso),
                channel: .direct,
                merchant: MerchantIdentity(name: "Claude", key: "claude", domain: "claude.ai"),
                kind: .charge,
                amount: Decimal(string: "18.50"),
                currency: "EUR",
                subject: "",
                sender: ""
            )
            item.file = FileSource(name: "statement-\(idx).pdf", kind: .pdf, page: 1)
            return item
        }
        let ledger = SubscriptionLedger.build(from: claudeMails + claudePDFs, asOf: day("2026-10-20"))
        #expect(ledger.candidates.count == 1)
        let sub = try #require(ledger.candidates.first)
        #expect(sub.price == Decimal(string: "20.00"))
        #expect(sub.currency == "USD")
        #expect(sub.confidence == .confirmed)
        #expect(sub.evidence.count == 8)

        // 2. FX guardrail: $20 USD email and €185 EUR CSV on the same day must NOT collapse into one occurrence.
        let smallUSD = MailEvidence(
            messageID: "<oa-small@openai.com>",
            date: day("2026-10-25"),
            channel: .direct,
            merchant: MerchantIdentity(name: "OpenAI", key: "openai", domain: "openai.com"),
            kind: .charge,
            amount: Decimal(string: "20.00"),
            currency: "USD",
            subject: "Receipt",
            sender: "OpenAI <invoice+statements@openai.com>"
        )
        var bigEUR = MailEvidence(
            messageID: "file:bank#10",
            date: day("2026-10-25"),
            channel: .direct,
            merchant: MerchantIdentity(name: "ChatGPT", key: "chatgpt", domain: "chatgpt.com"),
            kind: .charge,
            amount: Decimal(string: "185.00"),
            currency: "EUR",
            subject: "OPENAI PRO",
            sender: ""
        )
        bigEUR.file = FileSource(name: "bank.csv", kind: .csv, row: 10)
        let occs = SubscriptionLedger.occurrences([smallUSD, bigEUR], asOf: day("2026-11-01"))
        #expect(occs.count == 2)

        // 3. Direct/Stripe USD email beats PayPal EUR email on the same billing event.
        let paypalEUR = MailEvidence(
            messageID: "<pp-1@paypal.com>",
            date: day("2026-10-26"),
            channel: .payPal,
            merchant: MerchantIdentity(name: "OpenAI", key: "openai", domain: nil),
            kind: .charge,
            amount: Decimal(string: "18.40"),
            currency: "EUR",
            subject: "Receipt for your payment to OpenAI",
            sender: "service@paypal.com"
        )
        let ppOccs = SubscriptionLedger.occurrences([paypalEUR, smallUSD], asOf: day("2026-11-01"))
        #expect(ppOccs.count == 1)
        #expect(ppOccs.first?.amount == Decimal(string: "20.00"))
        #expect(ppOccs.first?.currency == "USD")
    }
}
