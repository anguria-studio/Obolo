import Foundation
import OboloCore
import Testing
@testable import OboloImport

/// Bank and card statement CSV parsing, merchant normalization (deterministic + mocked LLM
/// fallback), and end-to-end integration into `ImportFileReader` and `SubscriptionLedger`.
@Suite struct StatementCSVTests {
    typealias P = MailFinderPresentation

    private static let gmtCalendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .gmt
        return cal
    }()

    private func day(_ iso: String) -> Date {
        let parts = iso.split(separator: "-").compactMap { Int($0) }
        return DateComponents(calendar: Self.gmtCalendar, timeZone: .gmt, year: parts[0], month: parts[1], day: parts[2]).date!
    }

    // MARK: - Parser: Real-world bank & card statement shapes

    @Test func revolutStyleCSVSkipsPendingRevertedAndInternalMovements() throws {
        let csv = """
        Type,Product,Started Date,Completed Date,Description,Amount,Fee,Currency,State,Balance
        TOPUP,Current,2026-07-01 09:00:00,2026-07-01 09:00:01,Apple Pay Top-Up,500.00,0.00,EUR,COMPLETED,500.00
        CARD_PAYMENT,Current,2026-07-10 11:20:00,2026-07-11 04:00:00,NETFLIX.COM AMSTERDAM NL,-13.99,0.00,EUR,COMPLETED,486.01
        CARD_PAYMENT,Current,2026-07-12 08:00:00,,NETFLIX.COM AMSTERDAM NL,-13.99,0.00,EUR,REVERTED,486.01
        CARD_PAYMENT,Current,2026-07-15 10:15:00,,APPLE.COM/BILL 800-275-2273 IE,-2.99,0.00,EUR,PENDING,483.02
        EXCHANGE,Current,2026-07-18 12:00:00,2026-07-18 12:00:00,Exchanged to USD,-50.00,0.00,EUR,COMPLETED,436.01
        CARD_PAYMENT,Current,2026-08-10 11:20:00,2026-08-11 04:00:00,NETFLIX.COM AMSTERDAM NL,-13.99,0.00,EUR,COMPLETED,422.02
        CARD_PAYMENT,Current,2026-09-10 11:20:00,2026-09-11 04:00:00,NETFLIX.COM AMSTERDAM NL,-13.99,0.00,EUR,COMPLETED,408.03
        CARD_PAYMENT,Current,2026-10-10 11:20:00,2026-10-11 04:00:00,NETFLIX.COM AMSTERDAM NL,-13.99,0.00,EUR,COMPLETED,394.04
        """
        let parsed = try #require(StatementCSVParser.parse(csv))
        #expect(parsed.transactions.count == 4)
        #expect(parsed.transactions.allSatisfy { $0.direction == .debit && $0.amount == Decimal(string: "13.99") && $0.currency == "EUR" })
        #expect(parsed.transactions.map(\.date) == [day("2026-07-10"), day("2026-08-10"), day("2026-09-10"), day("2026-10-10")])
        #expect(parsed.transactions[0].rowNumber == 3)
    }

    @Test func italianBankSemicolonCSVWithPreambleSplitDebitCreditAndWindows1252() throws {
        let csv = """
        Banca Esempio S.p.A.;;;;
        Conto corrente;IT60X0542811101000000123456;;;
        Divisa;EUR;;;
        ;;;;
        Data operazione;Data valuta;Descrizione;Addebiti;Accrediti
        15/06/2026;15/06/2026;ADDEBITO DIRETTO SDD FASTWEB SPA;29,95;
        15/07/2026;15/07/2026;ADDEBITO DIRETTO SDD FASTWEB SPA;29,95;
        20/07/2026;20/07/2026;Stipendio luglio;;2.450,00
        15/08/2026;15/08/2026;ADDEBITO DIRETTO SDD FASTWEB SPA;29,95;
        15/09/2026;15/09/2026;ADDEBITO DIRETTO SDD FASTWEB SPA;29,95;
        18/09/2026;18/09/2026;PAGAMENTO POS CAFÉ ROMA;3,50;
        """
        let data = try #require(csv.data(using: .windowsCP1252))
        let parsed = try #require(StatementCSVParser.parse(data))
        #expect(parsed.inferredCurrency == "EUR")
        // Stipendio matches salary/stipendio noise filter; 4 Fastweb + 1 Café Roma remain.
        #expect(parsed.transactions.count == 5)
        let fastweb = parsed.transactions.filter { $0.rawDescription.contains("FASTWEB") }
        #expect(fastweb.count == 4)
        #expect(fastweb.map(\.date) == [day("2026-06-15"), day("2026-07-15"), day("2026-08-15"), day("2026-09-15")])
        #expect(fastweb.allSatisfy { $0.amount == Decimal(string: "29.95") && $0.currency == "EUR" && $0.direction == .debit })
        #expect(parsed.transactions.last?.rawDescription.contains("CAFÉ") == true)
    }

    @Test func usCreditCardPositiveChargesAndMDYDateDisambiguation() throws {
        let csv = """
        Transaction Date,Clearing Date,Description,Merchant,Category,Type,Amount (USD)
        07/20/2026,07/21/2026,SPOTIFY USA NEW YORK NY,Spotify,Entertainment,Purchase,11.99
        08/20/2026,08/21/2026,SPOTIFY USA NEW YORK NY,Spotify,Entertainment,Purchase,11.99
        08/25/2026,08/25/2026,ACH DEPOSIT INTERNET TRANSFER,Autopay Payment Thank You,Payment,Payment,-250.00
        09/20/2026,09/21/2026,SPOTIFY USA NEW YORK NY,Spotify,Entertainment,Purchase,11.99
        10/20/2026,10/21/2026,SPOTIFY USA NEW YORK NY,Spotify,Entertainment,Purchase,11.99
        10/22/2026,10/23/2026,SPOTIFY USA NEW YORK NY,Spotify,Entertainment,Refund,(11.99)
        """
        let parsed = try #require(StatementCSVParser.parse(csv))
        #expect(parsed.inferredCurrency == "USD")
        // Autopay payment is filtered as internal noise; 4 Spotify purchases + 1 refund remain.
        #expect(parsed.transactions.count == 5)
        let debits = parsed.transactions.filter { $0.direction == .debit }
        let credits = parsed.transactions.filter { $0.direction == .credit }
        #expect(debits.count == 4)
        #expect(credits.count == 1)
        #expect(debits.map(\.date) == [day("2026-07-20"), day("2026-08-20"), day("2026-09-20"), day("2026-10-20")])
        #expect(credits[0].date == day("2026-10-22") && credits[0].amount == Decimal(string: "11.99"))
    }

    @Test func dutchINGStyleCompactDateAndDirectionColumn() throws {
        let csv = """
        Datum;Naam / Omschrijving;Af Bij;Bedrag (EUR);Mededelingen
        20260705;CLAUDE.AI SAN FRANCISCO US;Af;20,00;Betaalautomaat
        20260805;CLAUDE.AI SAN FRANCISCO US;Af;20,00;Betaalautomaat
        20260810;ACME CORP;Bij;100,00;Overboeking
        20260905;CLAUDE.AI SAN FRANCISCO US;Af;20,00;Betaalautomaat
        """
        let parsed = try #require(StatementCSVParser.parse(csv))
        #expect(parsed.transactions.count == 4)
        #expect(parsed.transactions[0].date == day("2026-07-05") && parsed.transactions[0].direction == .debit)
        #expect(parsed.transactions[2].direction == .credit)
    }

    @Test func oboloSubscriptionListCSVIsNotMistakenForABankStatement() {
        let subscriptionCSV = """
        Name,Price,Currency,Billing Cycle,First Payment,Status
        Netflix,13.99,EUR,Monthly,2026-01-10,Active
        Spotify,10.99,EUR,Monthly,2026-02-10,Active
        """
        #expect(StatementCSVParser.parse(subscriptionCSV) == nil)
    }

    // MARK: - Merchant normalization & batched LLM fallback

    @Test func deterministicCleanerNormalizesCommonCardAndDirectDebitDescriptors() {
        let apple = StatementMerchantNormalizer.clean("APPLE.COM/BILL 800-275-2273 IE")
        #expect(apple.merchant.name == "Apple")
        #expect(apple.merchant.domain == "apple.com")
        #expect(apple.channel == .appStore)
        #expect(!apple.needsLLM)

        let netflix = StatementMerchantNormalizer.clean("CRV*NETFLIX.COM AMSTERDAM NL")
        #expect(netflix.merchant.key == "netflix")
        #expect(netflix.merchant.domain == "netflix.com")
        #expect(netflix.channel == .processor)
        #expect(!netflix.needsLLM)

        let spotify = StatementMerchantNormalizer.clean("PAYPAL *SPOTIFY 35314369001 LU")
        #expect(spotify.merchant.key == "spotify")
        #expect(spotify.channel == .payPal)
        #expect(!spotify.needsLLM)

        let youtube = StatementMerchantNormalizer.clean("GOOGLE *YOUTUBE PREMIUM G.CO/HELPPAY#")
        #expect(youtube.channel == .googlePlay)
        #expect(youtube.merchant.key.contains("youtube"))

        let cryptic = StatementMerchantNormalizer.clean("MSFT *E0100Q9X2 IE")
        #expect(cryptic.needsLLM)

        // Clean multi-word merchant names (as in Revolut/N26 statements) never trigger the LLM.
        #expect(!StatementMerchantNormalizer.clean("Bar Tabacchi San Marco").needsLLM)
        #expect(!StatementMerchantNormalizer.clean("Carrefour Express Via Roma").needsLLM)
        #expect(!StatementMerchantNormalizer.clean("Farmacia Centrale Srl").needsLLM)
    }

    @Test func personalTransfersAreFilteredOutOfStatementTransactions() throws {
        let csv = """
        Date,Description,Amount,Currency
        2026-07-05,Transfer to Marco Rossi,-45.00,EUR
        2026-07-10,Payment from Jane Smith,30.00,EUR
        2026-07-12,Bonifico a Luca Bianchi,-120.00,EUR
        2026-07-15,NETFLIX.COM AMSTERDAM NL,-13.99,EUR
        """
        let parsed = try #require(StatementCSVParser.parse(csv))
        #expect(parsed.transactions.count == 1)
        #expect(parsed.transactions[0].rawDescription.contains("NETFLIX"))
    }

    @Test func batchedLLMFallbackOnlyRunsForRecurringCrypticDescriptors() async throws {
        let csv = """
        Date,Description,Amount,Currency
        2026-07-05,NETFLIX.COM AMSTERDAM NL,-13.99,EUR
        2026-08-05,NETFLIX.COM AMSTERDAM NL,-13.99,EUR
        2026-09-05,NETFLIX.COM AMSTERDAM NL,-13.99,EUR
        2026-10-05,NETFLIX.COM AMSTERDAM NL,-13.99,EUR
        2026-07-12,MSFT *E0100Q IE,-7.00,EUR
        2026-08-12,MSFT *E0100Q IE,-7.00,EUR
        2026-09-12,MSFT *E0100Q IE,-7.00,EUR
        2026-10-12,MSFT *E0100Q IE,-7.00,EUR
        2026-08-19,SHP*ONE-OFF 8821,-19.50,EUR
        2026-07-01,BNK FEE*001,-2.00,EUR
        2026-08-01,BNK FEE*001,-2.00,EUR
        """
        let statement = try #require(StatementCSVParser.parse(csv))
        final class Recorder: @unchecked Sendable {
            private let lock = NSLock()
            var batches: [[String]] = []
            func record(_ batch: [String]) { lock.withLock { batches.append(batch) } }
        }
        let recorder = Recorder()

        let evidence = try await StatementMerchantNormalizer.evidence(
            from: statement,
            fileKey: "file:abc123",
            fileName: "bank.csv",
            sourceURL: nil
        ) { descriptors in
            recorder.record(descriptors)
            var result: [String: StatementMerchantNormalizer.ModelMerchant] = [:]
            for d in descriptors {
                if d.contains("MSFT") {
                    result[d] = .init(name: "Microsoft 365", domain: "microsoft.com", isNonMerchant: false)
                } else if d.contains("BNK FEE") {
                    result[d] = .init(name: "", domain: nil, isNonMerchant: true)
                }
            }
            return result
        }

        // Only the 2 recurring cryptic descriptors were sent in 1 batch; Netflix (clean domain)
        // and the single one-off cryptic row were never sent to the model.
        #expect(recorder.batches.count == 1)
        #expect(recorder.batches[0].count == 2)
        #expect(recorder.batches[0].contains { $0.contains("MSFT") })
        #expect(recorder.batches[0].contains { $0.contains("BNK FEE") })
        #expect(!recorder.batches[0].contains { $0.contains("NETFLIX") })
        #expect(!recorder.batches[0].contains { $0.contains("SHP*ONE-OFF") })

        // BNK FEE rows were filtered out via isNonMerchant=true; MSFT became Microsoft 365.
        let msft = evidence.filter { $0.merchant.name == "Microsoft 365" }
        #expect(msft.count == 4)
        #expect(msft.first?.merchant.domain == "microsoft.com")
        #expect(!evidence.contains { $0.excerpt.contains("BNK FEE") })
    }

    // MARK: - End-to-end ImportFileReader + SubscriptionLedger + Email Merge

    @Test func csvStatementDetectsSubscriptionsAndMergesWithEmailReceipts() async throws {
        let csv = """
        Started Date,Description,Amount,Currency,State
        2026-07-17 09:00:00,NETFLIX.COM AMSTERDAM NL,-13.99,EUR,COMPLETED
        2026-08-17 09:00:00,NETFLIX.COM AMSTERDAM NL,-13.99,EUR,COMPLETED
        2026-09-19 09:00:00,NETFLIX.COM AMSTERDAM NL,-13.99,EUR,COMPLETED
        2026-10-17 09:00:00,NETFLIX.COM AMSTERDAM NL,-13.99,EUR,COMPLETED
        2026-11-17 09:00:00,NETFLIX.COM AMSTERDAM NL,-13.99,EUR,COMPLETED
        2026-07-22 10:00:00,BLUE BOTTLE COFFEE,-5.40,EUR,COMPLETED
        2026-08-03 10:00:00,LOCAL SUPERMARKET,-64.20,EUR,COMPLETED
        """
        let data = Data(csv.utf8)
        let reader = ImportFileReader(extractDocument: { _ in [] }, defaultCurrency: "EUR")
        let read = await reader.read(data, name: "revolut-2026.csv", fileDate: nil, url: nil)
        #expect(read.outcome == .found)
        #expect(read.evidence.count == 7)

        // All rows share one base file key so duplicate detection and source counts treat the CSV as 1 file.
        let baseKeys = Set(read.evidence.map { ImportFileReader.baseKey(of: $0.messageID) })
        #expect(baseKeys == [read.key!])
        #expect(P.sources(read.evidence) == "1 file")

        // An email receipt on 17 Sep for the same 13.99 € merges with the 19 Sep bank settlement
        // into one payment (within the 5-day restated charge window), leaving 5 total monthly payments.
        let emailReceipt = MailEvidence(
            messageID: "<sep@netflix.com>",
            date: day("2026-09-17"),
            channel: .direct,
            merchant: MerchantIdentity(name: "Netflix", key: "netflix", domain: "netflix.com"),
            kind: .charge,
            amount: Decimal(string: "13.99"),
            currency: "EUR",
            subject: "Your Netflix receipt"
        )
        let merged = ImportFileRules.merged(mail: [emailReceipt], files: read.evidence)
        let ledger = SubscriptionLedger.build(from: merged, asOf: day("2026-12-04"))

        let netflix = try #require(ledger.candidates.first { $0.merchant.key == "netflix" })
        #expect(netflix.confidence == .confirmed)
        #expect(netflix.cycle == .monthly)
        #expect(netflix.price == Decimal(string: "13.99"))
        #expect(netflix.currency == "EUR")
        #expect(P.sources(netflix.evidence) == "1 email and 1 file")

        // One-off coffee and supermarket purchases are dismissed, never proposed as subscriptions.
        #expect(!ledger.candidates.contains { $0.merchant.key.contains("coffee") || $0.merchant.key.contains("supermarket") })

        // A CSV-only candidate must never claim its date came from a purchase confirmation email.
        let csvOnlyLedger = SubscriptionLedger.build(from: read.evidence, asOf: day("2026-12-04"))
        let csvOnlyNetflix = try #require(csvOnlyLedger.candidates.first { $0.merchant.key == "netflix" })
        #expect(!csvOnlyNetflix.prefill.usesPurchaseEmailDate)

        // Presentation formats CSV evidence with "Payment · CSV" and row number.
        let lines = P.mailLines(netflix.evidence, now: day("2026-12-04"))
        let csvLine = try #require(lines.first { $0.isFile })
        #expect(csvLine.kind == "Payment · CSV")
        #expect(csvLine.subject.hasPrefix("revolut-2026.csv, row "))
    }

    @Test func fileSourceDecodesLegacyPDFPayloadWithoutKindOrRow() throws {
        let legacy = Data(#"{"name":"invoice.pdf","page":2}"#.utf8)
        let decoded = try JSONDecoder().decode(FileSource.self, from: legacy)
        #expect(decoded.name == "invoice.pdf")
        #expect(decoded.kind == .pdf)
        #expect(decoded.page == 2)
        #expect(decoded.row == nil)
        #expect(!decoded.dateIsGuess)
    }

    @Test @MainActor func csvImportReconcilesMerchantsAgainstServiceCatalogForWebsiteCategoryManageURLAndLogo() async throws {
        let catalog = ServiceCatalog(services: [
            .init(name: "Spotify Premium", category: "Music", website: "spotify.com", manageURL: "https://www.spotify.com/account/"),
            .init(name: "Iliad Italia", category: "Utilities & telecom", website: "iliad.it", manageURL: "https://www.iliad.it/account/"),
            .init(name: "ChatGPT", category: "AI tools", website: "chatgpt.com"),
            .init(name: "Apple TV", category: "Streaming", website: "tv.apple.com"),
            .init(name: "Apple Music", category: "Music", website: "music.apple.com"),
        ])
        let csv = """
        Started Date,Description,Amount,Currency,State
        2026-07-05 10:00:00,Spotify,-10.99,EUR,COMPLETED
        2026-08-05 10:00:00,Spotify,-10.99,EUR,COMPLETED
        2026-09-05 10:00:00,Spotify,-10.99,EUR,COMPLETED
        2026-10-05 10:00:00,Spotify,-10.99,EUR,COMPLETED
        2026-07-10 10:00:00,Iliad,-9.99,EUR,COMPLETED
        2026-08-10 10:00:00,Iliad,-9.99,EUR,COMPLETED
        2026-09-10 10:00:00,Iliad,-9.99,EUR,COMPLETED
        2026-10-10 10:00:00,Iliad,-9.99,EUR,COMPLETED
        2026-07-15 10:00:00,OpenAI,-20.00,EUR,COMPLETED
        2026-08-15 10:00:00,OpenAI,-20.00,EUR,COMPLETED
        2026-09-15 10:00:00,OpenAI,-20.00,EUR,COMPLETED
        2026-10-15 10:00:00,OpenAI,-20.00,EUR,COMPLETED
        2026-07-20 10:00:00,Apple,-2.99,EUR,COMPLETED
        2026-08-20 10:00:00,Apple,-2.99,EUR,COMPLETED
        2026-09-20 10:00:00,Apple,-2.99,EUR,COMPLETED
        2026-10-20 10:00:00,Apple,-2.99,EUR,COMPLETED
        """
        let reader = ImportFileReader(extractDocument: { _ in [] }, defaultCurrency: "EUR", catalog: catalog)
        let read = await reader.read(Data(csv.utf8), name: "revolut.csv", fileDate: nil, url: nil)
        #expect(read.outcome == .found)

        let ledger = SubscriptionLedger.build(from: read.evidence, asOf: day("2026-11-01"))
        let byKey = Dictionary(uniqueKeysWithValues: ledger.candidates.map { ($0.merchant.key, $0) })

        // Even though Revolut's descriptions carry no domains, catalog reconciliation attaches them
        // so Import rows get logos immediately and Add pre-fills website, category, and Manage URL.
        let spotify = try #require(byKey["spotify"])
        #expect(spotify.merchant.domain == "spotify.com")
        let iliad = try #require(byKey["iliad"])
        #expect(iliad.merchant.domain == "iliad.it")
        let openai = try #require(byKey["openai"])
        #expect(openai.merchant.domain == "chatgpt.com")
        let apple = try #require(byKey["apple"])
        #expect(apple.merchant.domain == "apple.com")

        let mailImport = MailImport()
        mailImport.services = catalog
        let host = MailImportTests.FakeHost()

        let spotifyPrefill = mailImport.listFilled(P.prefill(spotify), merchant: spotify.merchant, product: spotify.product, model: host)
        #expect(spotifyPrefill.website == "spotify.com")
        #expect(spotifyPrefill.categoryID == ServiceCatalog.categoryID(for: "Music", in: Category.seeded))
        #expect(spotifyPrefill.manageURLText == "https://www.spotify.com/account/")

        let iliadPrefill = mailImport.listFilled(P.prefill(iliad), merchant: iliad.merchant, product: iliad.product, model: host)
        #expect(iliadPrefill.website == "iliad.it")
        #expect(iliadPrefill.categoryID == ServiceCatalog.categoryID(for: "Utilities & telecom", in: Category.seeded))
        #expect(iliadPrefill.manageURLText == "https://www.iliad.it/account/")

        let openaiPrefill = mailImport.listFilled(P.prefill(openai), merchant: openai.merchant, product: openai.product, model: host)
        #expect(openaiPrefill.website == "chatgpt.com")
        #expect(openaiPrefill.categoryID == ServiceCatalog.categoryID(for: "AI tools", in: Category.seeded))

        // Apple is ambiguous across Apple TV / Apple Music: website fills for the logo, category stays unset.
        let applePrefill = mailImport.listFilled(P.prefill(apple), merchant: apple.merchant, product: apple.product, model: host)
        #expect(applePrefill.website == "apple.com")
        #expect(applePrefill.categoryID == nil)
    }

    @Test func parsesCustomStatementWithLongPreambleAndMoneyInOutHeader() throws {
        // Synthetic bank export with a 38-row account summary preamble before the transaction header
        // and a combined "Money in/out" signed amount column.
        var lines: [String] = [
            "\"Current Accounts Summaries\",,,,,,,",
            "\"Personal Account (EUR)\",,,,,,,",
        ]
        for i in 1...36 {
            lines.append("\"Summary row \(i)\",value\(i),,,,,,")
        }
        lines += [
            "Date,Description,Category,\"Money in/out\",Balance,\"Tax withheld\",\"Other taxes\",Fees",
            "\"Jan 3, 2026\",LastPass,Merchant,-€57.10,\"€1,317.88\",€0.00,€0.00,€0.00",
            "\"Jan 4, 2026\",Anthropic,Merchant,-€21.96,\"€1,295.92\",€0.00,€0.00,€0.00",
            "\"Jan 6, 2026\",\"Payment from Friend\",\"Top up\",€196.00,\"€1,491.92\",€0.00,€0.00,€0.00",
            "\"Jan 15, 2026\",\"Google One\",Refund,€12.43,\"€1,504.35\",€0.00,€0.00,€0.00",
            "Total,,,\"-€66.63\",,€0.00,€0.00,€0.00",
        ]
        let csv = lines.joined(separator: "\n")

        #expect(StatementCSVParser.recognizesLayout(csv))
        #expect(ImportDrop.csvKind(text: csv) == .statement)

        let parsed = try #require(StatementCSVParser.parse(csv))
        #expect(parsed.inferredCurrency == "EUR")
        #expect(parsed.transactions.count == 3)

        let lastPass = try #require(parsed.transactions.first { $0.rawDescription == "LastPass" })
        #expect(lastPass.amount == Decimal(string: "57.10"))
        #expect(lastPass.direction == .debit)
        #expect(lastPass.currency == "EUR")

        let refund = try #require(parsed.transactions.first { $0.rawDescription == "Google One" })
        #expect(refund.amount == Decimal(string: "12.43"))
        #expect(refund.direction == .credit)
    }

    @Test @MainActor func corporateSubsidiaryDescriptorsReconcileToCatalogServiceAndLogo() throws {
        let catalog = ServiceCatalog(services: [
            .init(name: "Basic-Fit", category: "Fitness & health", website: "basic-fit.com", manageURL: "https://my.basic-fit.com/"),
            .init(name: "Netflix", category: "Streaming", website: "netflix.com"),
        ])

        let basicFit = StatementMerchantNormalizer.clean("Basic Fit Ii Sa", catalog: catalog)
        #expect(basicFit.merchant.name == "Basic-Fit")
        #expect(basicFit.merchant.domain == "basic-fit.com")
        #expect(MerchantResolver.isSame(basicFit.merchant, MerchantResolver.identity(named: "Basic-Fit", sender: "")))

        let netflix = StatementMerchantNormalizer.clean("Netflix International B.V.", catalog: catalog)
        #expect(netflix.merchant.name == "Netflix")
        #expect(netflix.merchant.domain == "netflix.com")
    }

    @Test func explicitPurchaseAndRefundTypesKeepDirectionEvenOneToOne() throws {
        let csv = """
        Transaction Date,Description,Type,Amount (USD)
        07/20/2026,SPOTIFY USA,Purchase,11.99
        07/22/2026,SPOTIFY USA,Refund,-11.99
        """
        let parsed = try #require(StatementCSVParser.parse(csv))
        #expect(parsed.transactions.count == 2)
        #expect(parsed.transactions[0].direction == .debit)
        #expect(parsed.transactions[0].amount == Decimal(string: "11.99"))
        #expect(parsed.transactions[1].direction == .credit)
        #expect(parsed.transactions[1].amount == Decimal(string: "11.99"))
    }

    @Test func fullISOCurrenciesAndQualifiedDollarSymbolsAreNotSubstituted() throws {
        let csv = """
        Date,Description,Amount
        2026-07-01,Taiwan News,-99 TWD
        2026-07-05,Maple Cloud,-CA$9.99
        2026-07-10,Harbour Audio,-A$14.50
        2026-07-15,Island Press,-NT$120
        """
        let parsed = try #require(StatementCSVParser.parse(csv, fallbackCurrency: "EUR"))
        #expect(parsed.transactions.count == 4)
        #expect(parsed.transactions[0].currency == "TWD")
        #expect(parsed.transactions[0].amount == Decimal(99))
        #expect(parsed.transactions[1].currency == "CAD")
        #expect(parsed.transactions[1].amount == Decimal(string: "9.99"))
        #expect(parsed.transactions[2].currency == "AUD")
        #expect(parsed.transactions[2].amount == Decimal(string: "14.50"))
        #expect(parsed.transactions[3].currency == "TWD")
        #expect(parsed.transactions[3].amount == Decimal(120))
    }

    @Test func ambiguousMonthlySlashDatesRespectUSCurrencyHint() throws {
        let csv = """
        Date,Description,Amount
        01/05/2026,SPOTIFY USA,-$11.99
        02/05/2026,SPOTIFY USA,-$11.99
        03/05/2026,SPOTIFY USA,-$11.99
        """
        let parsed = try #require(StatementCSVParser.parse(csv, fallbackCurrency: "EUR"))
        #expect(parsed.transactions.count == 3)
        let cal = StatementCSVParser.gmtCalendar
        let monthsAndDays = parsed.transactions.map {
            let comps = cal.dateComponents([.month, .day], from: $0.date)
            return (comps.month, comps.day)
        }
        #expect(monthsAndDays[0].0 == 1 && monthsAndDays[0].1 == 5)
        #expect(monthsAndDays[1].0 == 2 && monthsAndDays[1].1 == 5)
        #expect(monthsAndDays[2].0 == 3 && monthsAndDays[2].1 == 5)
    }

    @Test func creditCardPurchaseTypeIsDebitAndCreditCardAloneFollowsSign() throws {
        let csv = """
        Date,Description,Type,Amount
        2026-07-05,SPOTIFY,Credit Card Purchase,-12.99
        2026-07-10,NETFLIX,Credit Card,-15.99
        2026-07-12,NETFLIX,Credit Card,15.99
        """
        let parsed = try #require(StatementCSVParser.parse(csv, fallbackCurrency: "EUR"))
        #expect(parsed.transactions.count == 3)
        #expect(parsed.transactions[0].direction == .debit)
        #expect(parsed.transactions[0].amount == Decimal(string: "12.99"))
        #expect(parsed.transactions[1].direction == .debit)
        #expect(parsed.transactions[2].direction == .credit)
    }

    @Test func explicitCurrencyCodeAndHeaderTakePrecedenceOverAmbiguousSymbols() throws {
        let cadCSV = """
        Date,Description,Amount (CAD)
        2026-07-05,Maple Cloud,-$12.99
        2026-08-05,Maple Cloud,-$12.99
        """
        let cadParsed = try #require(StatementCSVParser.parse(cadCSV, fallbackCurrency: "EUR"))
        #expect(cadParsed.transactions.count == 2)
        #expect(cadParsed.transactions.allSatisfy { $0.currency == "CAD" })

        let cnyCSV = """
        Date,Description,Amount
        2026-07-05,Cloud Storage,-¥12.99 CNY
        2026-08-05,Cloud Storage,-¥12.99 CNY
        """
        let cnyParsed = try #require(StatementCSVParser.parse(cnyCSV, fallbackCurrency: "EUR"))
        #expect(cnyParsed.transactions.count == 2)
        #expect(cnyParsed.transactions.allSatisfy { $0.currency == "CNY" })

        // Bare "$" in Currency column must not override explicit "Amount (CAD)" header.
        let dollarColCSV = """
        Date,Description,Currency,Amount (CAD)
        2026-07-05,Maple Cloud,$,-12.99
        2026-08-05,Maple Cloud,$,-12.99
        """
        let dollarColParsed = try #require(StatementCSVParser.parse(dollarColCSV, fallbackCurrency: "EUR"))
        #expect(dollarColParsed.transactions.count == 2)
        #expect(dollarColParsed.transactions.allSatisfy { $0.currency == "CAD" })

        // Bare "$" in "Amount ($)" header must not override explicit "Account currency,CAD" preamble.
        let preambleCADCSV = """
        Account currency,CAD
        Date,Description,Amount ($)
        2026-07-05,Maple Cloud,-$12.99
        2026-08-05,Maple Cloud,-$12.99
        """
        let preambleCADParsed = try #require(StatementCSVParser.parse(preambleCADCSV, fallbackCurrency: "EUR"))
        #expect(preambleCADParsed.inferredCurrency == "CAD")
        #expect(preambleCADParsed.transactions.count == 2)
        #expect(preambleCADParsed.transactions.allSatisfy { $0.currency == "CAD" })
    }

    @Test func compoundPOSPurchaseAndPOSRefundKeepDistinctDirections() throws {
        let csv = """
        Date,Description,Type,Amount (USD)
        2026-07-05,NORTHWIND,POS Purchase,12.99
        2026-07-07,NORTHWIND,POS Refund,12.99
        """
        let parsed = try #require(StatementCSVParser.parse(csv))
        #expect(parsed.transactions.count == 2)
        #expect(parsed.transactions[0].direction == .debit)
        #expect(parsed.transactions[1].direction == .credit)
    }
}
