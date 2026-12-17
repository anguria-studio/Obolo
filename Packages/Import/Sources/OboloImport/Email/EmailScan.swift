import Foundation
import OSLog

/// The email window: two years back from now, in whole days.
struct EmailScanWindow: Sendable, Equatable {
    static let years = 2
    /// Midnight two years ago.
    let start: Date
    /// Midnight tomorrow: today is included.
    let end: Date
    /// Calendar months, newest first; the oldest starts at `start`.
    let months: [Range<Date>]
    /// Three months each, newest first.
    let quarters: [Range<Date>]
    /// Six months each, newest first: the periods Gmail's narrowed searches run over.
    let halfYears: [Range<Date>]

    init(now: Date, calendar: Calendar) {
        let today = calendar.startOfDay(for: now)
        start = calendar.date(byAdding: .year, value: -Self.years, to: today)!
        end = calendar.date(byAdding: .day, value: 1, to: today)!
        var months = [Range<Date>]()
        var upper = end
        while upper > start {
            let monthStart = calendar.dateInterval(of: .month, for: upper.addingTimeInterval(-1))!.start
            let lower = max(start, monthStart)
            months.append(lower..<upper)
            upper = lower
        }
        self.months = months
        quarters = stride(from: 0, to: months.count, by: 3).map { index in
            months[min(index + 2, months.count - 1)].lowerBound..<months[index].upperBound
        }
        halfYears = stride(from: 0, to: months.count, by: 6).map { index in
            months[min(index + 5, months.count - 1)].lowerBound..<months[index].upperBound
        }
    }
}

/// One listing of a scan: a period of one folder of one account.
struct EmailSearch: Sendable, Equatable {
    enum Kind: Sendable, Equatable {
        /// Every message received in the period; billing subjects and payment intermediaries
        /// are kept on this Mac (`MailHeader.isBillingSubject`).
        case folder
        /// Gmail, narrowed with X-GM-RAW to billing mail: what the queries find is kept.
        case gmailBilling
        /// Gmail, narrowed to sign-ups (contracts, mandates, welcome mail with a price).
        case gmailEnrolment
    }

    let period: Range<Date>
    let account: Int
    let folder: IMAPFolder
    let kind: Kind

    /// Every listing of a scan, newest period first and, within a period, the accounts and their
    /// folders in order, so the newest mail of every account comes before older mail of any.
    /// A Gmail account whose All Mail is read is narrowed by quarter; other folders go by month.
    static func plan(window: EmailScanWindow, accounts: [(narrowed: Bool, folders: [IMAPFolder])]) -> [EmailSearch] {
        var searches = [EmailSearch]()
        for (index, account) in accounts.enumerated() {
            if account.narrowed, let folder = account.folders.first {
                for span in window.halfYears {
                    searches.append(EmailSearch(period: span, account: index, folder: folder, kind: .gmailBilling))
                    searches.append(EmailSearch(period: span, account: index, folder: folder, kind: .gmailEnrolment))
                }
            } else {
                for month in window.months {
                    for folder in account.folders {
                        searches.append(EmailSearch(period: month, account: index, folder: folder, kind: .folder))
                    }
                }
            }
        }
        return searches.enumerated().sorted { lhs, rhs in
            let (a, b) = (lhs.element.period, rhs.element.period)
            if a.upperBound != b.upperBound { return a.upperBound > b.upperBound }
            if a.lowerBound != b.lowerBound { return a.lowerBound > b.lowerBound }
            if lhs.element.account != rhs.element.account { return lhs.element.account < rhs.element.account }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }
}

/// X-GM-RAW queries that narrow a Gmail listing to billing mail, from the Gmail reader's search
/// terms. Dates are not part of them: SINCE and BEFORE bound every search.
enum GmailNarrowing {
    static func queries(_ kind: EmailSearch.Kind) -> [String] {
        let baseTail = "-in:sent -in:drafts"
        // Exclude Promotions, Social and Forums on keyword/enrolment queries: marketing and social
        // digests routinely match trial/subscription/welcome terms, while real bills and receipts
        // land in Primary or Updates. Intermediary sender queries stay unfiltered as a safety net.
        let filteredTail = "-in:sent -in:drafts -category:promotions -category:social -category:forums"
        func senders(_ channels: Set<MailEvidence.Channel>) -> [String] {
            MerchantResolver.intermediarySenders.filter { channels.contains($0.channel) }.map { "from:" + $0.sender }
        }
        // Gmail's brace operator treats its operands as alternatives.
        func anyOf(_ terms: [String]) -> String { "{\(terms.joined(separator: " "))}" }
        switch kind {
        case .folder:
            return []
        case .gmailBilling:
            let keywordGroups = [Terms.payments, Terms.subscriptions, Terms.lifecycle, Terms.attachments] + Terms.receiptPhrases
            let senderGroups = [senders([.googlePlay]), senders([.payPal]), senders([.appStore, .processor])]
            return keywordGroups.filter { !$0.isEmpty }.map { "\(anyOf($0)) \(filteredTail)" } +
                senderGroups.filter { !$0.isEmpty }.map { "\(anyOf($0)) \(baseTail)" }
        case .gmailEnrolment:
            return [anyOf(Terms.contractDocuments) + " " + filteredTail] +
                Terms.cadences.map { "\(anyOf(Terms.welcomeSubjects)) \(anyOf($0)) \(filteredTail)" } +
                [anyOf(Terms.mandateSubjects) + " " + filteredTail]
        }
    }

    /// No query holds more than this many quoted phrases: a long OR group of phrases was seen to
    /// make Gmail match a whole mailbox.
    static let maxQuotedPhrases = 12

    // English, Italian, French, German, Spanish, Dutch and Portuguese. Gmail matches whole
    // words, so German compounds and accented spellings that mail often drops are listed.
    enum Terms {
        static func subjects(_ words: String) -> [String] { words.split(separator: " ").map { "subject:\($0)" } }
        static func files(_ words: String) -> [String] { words.split(separator: " ").map { "filename:\($0)" } }
        static func phrases(_ items: [String], subject: Bool = false) -> [String] {
            items.map { (subject ? "subject:" : "") + "\"\($0)\"" }
        }

        static let payments = subjects("""
            receipt receipts invoice invoices payment payments billing charged \
            ricevuta ricevute fattura fatture pagamento pagamenti addebito bolletta \
            reçu recu facture factures paiement prélèvement prelevement \
            rechnung quittung zahlung zahlungsbestätigung beleg abbuchung \
            recibo factura facturas pago cobro \
            factuur betaling ontvangstbewijs betaalbewijs incasso \
            fatura cobrança cobranca
            """)
        static let subscriptions = subjects("""
            subscription subscriptions renewal renews renewed membership trial \
            abbonamento abbonamenti rinnovo rinnovato iscrizione \
            abonnement renouvellement adhésion \
            abo verlängerung mitgliedschaft testphase probeabo \
            suscripción suscripcion renovación membresía \
            lidmaatschap verlenging proefperiode \
            assinatura subscrição renovação mensalidade
            """) + phrases(["free trial", "prova gratuita", "periodo di prova", "essai gratuit", "période d'essai",
                            "prueba gratuita", "teste grátis"], subject: true)
        static let lifecycle = subjects("""
            cancelled canceled cancellation expired expiring refund \
            disdetta annullato annullamento cancellazione scaduto rimborso \
            résiliation annulation expiré remboursement \
            kündigung gekündigt abgelaufen erstattung preisänderung preiserhöhung \
            cancelación cancelada caducado reembolso \
            opzegging opgezegd verlopen terugbetaling prijswijziging prijsverhoging \
            cancelamento expirou reajuste
            """) + phrases(["price change", "price increase", "nuovo prezzo", "nouveau prix", "nuevo precio", "novo preço"],
                           subject: true)
        static let attachments = files("invoice receipt fattura ricevuta facture recu rechnung quittung factura recibo factuur fatura")
        static let receiptPhrases = chunked(phrases([
            "amount paid", "amount charged", "payment received", "next billing date", "next payment", "billing period", "renews on",
            "importo pagato", "prossimo addebito", "periodo di fatturazione", "rinnovo automatico",
            "montant payé", "prochain prélèvement", "prochain paiement", "renouvellement automatique",
            "Rechnungsbetrag", "nächste Zahlung", "Abrechnungszeitraum", "importe pagado", "próximo pago", "renovación automática",
            "betaald bedrag", "volgende betaling", "valor pago", "próxima cobrança", "renovação automática",
            "automatically renew", "automatically renews", "renews automatically", "auto-renewing subscription",
            "successfully subscribed", "authorize us to charge",
            "si rinnova automaticamente", "si rinnoverà automaticamente", "se renouvelle automatiquement",
            "verlängert sich automatisch", "se renueva automáticamente", "wordt automatisch verlengd", "renova automaticamente",
        ]), size: maxQuotedPhrases)

        // Contracts, policies and mandates arrive under any subject ("Thanks for joining us!").
        static let contractDocuments = files("""
            contract contracts contratto contrat vertrag contrato overeenkomst agreement \
            mandate mandat mandato sepa lastschriftmandat \
            membership lidmaatschap lidmaatschapsovereenkomst mitgliedschaft mitgliedsvertrag adhesion adesione
            """)
        // A welcome subject alone matches every newsletter; a stated price cadence marks a paid plan.
        static let welcomeSubjects = subjects("""
            welcome benvenuto benvenuta benvenuti bienvenue willkommen bienvenido bienvenida welkom \
            membership iscrizione adesione adhésion mitgliedschaft membresía lidmaatschap inscrição
            """) + phrases(["bem-vindo", "bem-vinda"], subject: true)
        static let cadences = chunked(phrases([
            "per month", "a month", "per year", "a year", "4 weeks", "every 4 weeks",
            "al mese", "all'anno", "4 settimane",
            "par mois", "par an", "4 semaines",
            "pro Monat", "im Monat", "pro Jahr", "4 Wochen",
            "al mes", "por mes", "al año", "4 semanas",
            "per maand", "per jaar", "4 weken",
            "por mês", "por ano",
        ]), size: maxQuotedPhrases - 2)
        static let mandateSubjects = subjects("""
            sepa lastschrift lastschriftmandat einzugsermächtigung domiciliazione domiciliación domiciliacion machtiging
            """) + phrases(["direct debit", "addebito diretto", "mandato di addebito", "mandat de prélèvement", "mandat de prelevement",
                            "prélèvement automatique", "prelevement automatique", "automatische incasso", "adeudo directo",
                            "débito direto", "débito em conta", "débito automático"], subject: true)

        /// Splits `items` into the fewest groups of at most `size`, as even as possible.
        static func chunked(_ items: [String], size: Int) -> [[String]] {
            guard !items.isEmpty, size > 0 else { return [] }
            let groups = (items.count + size - 1) / size
            let per = (items.count + groups - 1) / groups
            return stride(from: 0, to: items.count, by: per).map { Array(items[$0..<min($0 + per, items.count)]) }
        }
    }
}

/// A scan ready to run over IMAP: what `MailScan` needs, and the open connections.
@MainActor
struct EmailScanPlan {
    let window: EmailScanWindow
    let searches: [EmailSearch]
    let scopes: [MailScan.Scope]
    let source: MailScan.Source
    let sessions: [IMAPAccountSession]
    /// The index in the scan's accounts of the account a listed message is credited to; nil
    /// for one never listed: the account it was read from, or a Gmail account that holds it
    /// too (`EmailScanSource.linkAccount`).
    var messageAccount: @MainActor (String) -> Int? = { _ in nil }

    /// Signs out of every account.
    func close() async {
        for session in sessions { await session.close() }
    }
}

enum EmailImport {
    /// Signs in to every account, finds the folders to read, and returns the scan's scopes and
    /// source for `MailScan(scopes:asOf:)` and `MailScan.run(using:)`. Throws `EmailError`.
    @MainActor
    static func prepare(accounts: [EmailAccount], now: Date = Date(), calendar: Calendar = .current,
                        timeouts: IMAPTimeouts = .standard) async throws -> EmailScanPlan {
        do {
            return try await prepareNamingAccount(accounts: accounts, now: now, calendar: calendar, timeouts: timeouts)
        } catch let failure as MailFinder.SignInFailure {
            throw failure.error
        }
    }

    /// `prepare`, throwing `MailFinder.SignInFailure`: the `EmailError` with the index of the
    /// account that failed, so Import can send the user back to that account.
    @MainActor
    static func prepareNamingAccount(accounts: [EmailAccount], now: Date = Date(), calendar: Calendar = .current,
                                     timeouts: IMAPTimeouts = .standard) async throws -> EmailScanPlan {
        var sessions = [IMAPAccountSession]()
        var read = [(narrowed: Bool, folders: [IMAPFolder])]()
        // Per account: the server is Gmail's (Google Workspace too), by what it says of itself.
        var gmail = [Bool]()
        do {
            for account in accounts {
                let session = IMAPAccountSession(account: account, timeouts: timeouts)
                sessions.append(session)
                let capabilities = try await session.signIn()
                let folders = IMAPFolder.select(try await session.folders())
                let narrowed = capabilities.contains("x-gm-ext-1") && folders.count == 1 && folders[0].has("\\All")
                read.append((narrowed, folders))
                gmail.append(capabilities.contains("x-gm-ext-1"))
            }
        } catch {
            for session in sessions { await session.close() }
            if error is CancellationError { throw error }
            throw MailFinder.SignInFailure(account: max(0, sessions.count - 1), error: error)
        }
        let window = EmailScanWindow(now: now, calendar: calendar)
        let searches = EmailSearch.plan(window: window, accounts: read)
        let reader = EmailScanSource(accounts: accounts, sessions: sessions, searches: searches,
                                     folders: read.map(\.folders), narrowed: read.map(\.narrowed), gmail: gmail,
                                     window: window.start..<window.end, calendar: calendar)
        return EmailScanPlan(window: window, searches: searches, scopes: searches.map { reader.scope($0) },
                             source: reader.source(), sessions: sessions,
                             messageAccount: { [reader] id in reader.linkAccount(id) })
    }

    /// Signs in, lists the folders and signs out: what the setup screens check. Throws `EmailError`.
    static func checkSignIn(_ account: EmailAccount, timeouts: IMAPTimeouts = .standard) async throws {
        let session = IMAPAccountSession(account: account, timeouts: timeouts)
        do {
            _ = try await session.signIn()
            _ = try await session.folders()
        } catch {
            await session.close()
            throw error
        }
        await session.close()
    }
}

/// `MailScan.Source` over IMAP accounts. Listing reads envelopes; each message is then read by
/// its parts (`IMAPAccountSession.content`), decoded by `EmailMIME`.
@MainActor
final class EmailScanSource {
    struct Located {
        let account: Int
        let folder: IMAPFolder
        let uidValidity: UInt32
        let uid: UInt32
        let header: MailTriage.Header
        let hasMessageID: Bool
    }

    private struct Listing {
        let uids: [UInt32]
        let uidValidity: UInt32
        /// Kept on this Mac by subject and sender; false when the server's narrowing chose them.
        let filtered: Bool
    }

    /// Envelopes per FETCH, and messages per page of a scope.
    static let batchSize = 100
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "studio.anguria.obolo.mailpreview", category: "EmailScan")

    let accounts: [EmailAccount]
    let sessions: [IMAPAccountSession]
    let searches: [EmailSearch]
    let folders: [[IMAPFolder]]
    let calendar: Calendar
    /// The whole email window: what a folder's survey searches.
    let window: Range<Date>
    /// Per account: Gmail narrowing is in use. Turned off for good when the server refuses it.
    private(set) var narrowed: [Bool]
    private(set) var located: [String: Located] = [:]
    /// Per account: the server is Gmail's, where a message can be opened by its Message-ID.
    let gmail: [Bool]
    /// A message first listed by an account that is not Gmail, and the first Gmail account
    /// that listed it too.
    private var gmailCopy: [String: Int] = [:]
    private var listings: [String: Listing] = [:]
    private struct PendingSurvey {
        let id: UUID
        let task: Task<Survey, Error>
        var waiters: Int
    }

    /// What each folder holds in the whole window, learnt the first time one of its periods is
    /// listed, and the surveys under way.
    private var surveys: [String: Survey] = [:]
    private var surveying: [String: PendingSurvey] = [:]
    /// Envelopes of small folders, read once by their survey and shared by all their periods.
    private var surveyedEnvelopes: [String: [UInt32: IMAPEnvelope]] = [:]

    /// A folder over the whole window.
    enum Survey: Sendable, Equatable {
        /// Nothing received in the window: every period of the folder is answered without the network.
        case empty
        /// Few enough messages that their envelopes were read at once; periods are cut from them.
        case small(uidValidity: UInt32)
        /// Each period is searched on the server.
        case large
    }

    /// Up to this many messages in the window, a folder's envelopes are read in one go by its
    /// survey instead of one search per period.
    static let smallFolderLimit = 300

    init(accounts: [EmailAccount], sessions: [IMAPAccountSession], searches: [EmailSearch], folders: [[IMAPFolder]],
         narrowed: [Bool], gmail: [Bool] = [], window: Range<Date>, calendar: Calendar) {
        self.window = window
        self.gmail = gmail
        self.accounts = accounts
        self.sessions = sessions
        self.searches = searches
        self.folders = folders
        self.narrowed = narrowed
        self.calendar = calendar
    }

    private func isGmail(_ account: Int) -> Bool {
        gmail.indices.contains(account) && gmail[account]
    }

    /// The account a listed message is credited to, for VIEW ↗: the one it was read from,
    /// unless that one is not Gmail and a Gmail account holds the message too. Gmail wins,
    /// because only there does the email have a link. Nil for a message never listed.
    func linkAccount(_ id: String) -> Int? {
        gmailCopy[id] ?? located[id]?.account
    }

    func scope(_ search: EmailSearch) -> MailScan.Scope {
        let place = accounts.count > 1 ? "\(accounts[search.account].address) · \(search.folder.label)" : search.folder.label
        switch search.kind {
        case .folder:
            return MailScan.Scope(label: "\(search.period.lowerBound.formatted(.dateTime.month(.wide).year())) in \(place)",
                                  logName: "imapFolder")
        case .gmailBilling, .gmailEnrolment:
            let last = search.period.upperBound.addingTimeInterval(-1)
            let label = "\(search.period.lowerBound.formatted(.dateTime.month(.abbreviated))) – \(last.formatted(.dateTime.month(.abbreviated).year())) in \(place)"
            return search.kind == .gmailBilling
                ? MailScan.Scope(label: label, logName: "gmailBilling")
                : MailScan.Scope(label: label, logName: "gmailEnrolment", readsAllPDFs: true)
        }
    }

    func source() -> MailScan.Source {
        let owners = accounts.map { MailScan.Source.Owner(address: $0.address, name: $0.holderName) }
        return MailScan.Source(
            list: { [self] index, token in try await list(index, token) },
            header: { [self] id in
                guard let entry = located[id] else { throw EmailError.messageUnavailable }
                return entry.header
            },
            message: { [self] id, readAllPDFs in try await message(id, readAllPDFs: readAllPDFs) },
            fetchMessages: { [self] requests in try await fetchMessages(requests) },
            extract: { message, date, messageID in
                try await MailExtraction.evidence(in: message, date: date, messageID: messageID)
            },
            extractCompletion: { message, date, messageID, template in
                try await MailExtraction.evidenceForSeriesSibling(in: message, date: date, messageID: messageID, template: template)
            },
            extractOneOff: { message, date, messageID, asOf in
                try await MailExtraction.evidenceForOneOff(in: message, date: date, messageID: messageID, asOf: asOf)
            },
            // Email has no app link to open a message in.
            sourceURL: { _ in nil },
            isMessageLevel: { ($0 as? EmailError)?.isMessageLevel ?? false },
            ownerAddress: owners.first?.address,
            ownerName: owners.first?.name,
            otherOwners: Array(owners.dropFirst()),
            extractionStats: { MailExtraction.stats },
            listOlder: { [self] address, period, token in try await listOlder(address, period, token) }
        )
    }

    // MARK: Listing

    func list(_ index: Int, _ token: String?) async throws -> MailScan.Page {
        let search = searches[index]
        let key = "scope-\(index)"
        let listing: Listing
        if let cached = listings[key] {
            listing = cached
        } else {
            listing = try await makeListing(for: search)
            listings[key] = listing
        }
        return try await page(listing, key: key, account: search.account, folder: search.folder, token: token, filtered: listing.filtered)
    }

    private func makeListing(for search: EmailSearch) async throws -> Listing {
        let session = sessions[search.account]
        if search.kind != .folder, narrowed[search.account] {
            var found = Set<UInt32>()
            var validity: UInt32 = 0
            do {
                for query in GmailNarrowing.queries(search.kind) {
                    let result = try await session.search(search.folder, days: search.period, .gmailRaw(query), calendar: calendar)
                    found.formUnion(result.uids)
                    validity = result.uidValidity
                }
                return Listing(uids: found.sorted(by: >), uidValidity: validity, filtered: false)
            } catch EmailError.commandRejected {
                Self.log.notice("The server refused X-GM-RAW; listing this account without narrowing.")
                narrowed[search.account] = false
            }
        }
        // Without narrowing, the billing listing reads the whole period and the enrolment one adds nothing.
        guard search.kind != .gmailEnrolment else { return Listing(uids: [], uidValidity: 0, filtered: true) }
        let key = Self.folderKey(search.account, search.folder)
        switch try await survey(search.account, search.folder) {
        case .empty:
            return Listing(uids: [], uidValidity: 0, filtered: true)
        case .small(let validity):
            // The server files a message under a day in its own time zone; one on the edge of the
            // window belongs to the nearest period, so none is lost between them.
            let latest = window.upperBound.addingTimeInterval(-1)
            let uids = (surveyedEnvelopes[key] ?? [:]).values
                .filter { search.period.contains(min(max($0.date, window.lowerBound), latest)) }
                .map(\.uid).sorted(by: >)
            return Listing(uids: uids, uidValidity: validity, filtered: true)
        case .large:
            let result = try await session.search(search.folder, days: search.period, .all, calendar: calendar)
            return Listing(uids: result.uids, uidValidity: result.uidValidity, filtered: true)
        }
    }

    private static func folderKey(_ account: Int, _ folder: IMAPFolder) -> String {
        "\(account)|" + folder.name.map { String(format: "%02x", $0) }.joined()
    }

    /// The folder's survey, made once: EXAMINE's EXISTS of 0 answers it for free; otherwise one
    /// search over the whole window, and for a small folder its envelopes.
    func survey(_ account: Int, _ folder: IMAPFolder) async throws -> Survey {
        let key = Self.folderKey(account, folder)
        if let known = surveys[key] { return known }
        let pending: PendingSurvey
        if var running = surveying[key] {
            running.waiters += 1
            surveying[key] = running
            pending = running
        } else {
            let task = Task { try await self.makeSurvey(account, folder, key: key) }
            pending = PendingSurvey(id: UUID(), task: task, waiters: 1)
            surveying[key] = pending
        }
        var cancelledWaiter = false
        defer {
            if !cancelledWaiter { releaseSurveyWaiter(key: key, id: pending.id, cancelIfEmpty: false) }
        }
        do {
            let survey = try await withTaskCancellationHandler {
                try await pending.task.value
            } onCancel: {
                Task { @MainActor [weak self] in
                    self?.releaseSurveyWaiter(key: key, id: pending.id, cancelIfEmpty: true)
                }
            }
            surveys[key] = survey
            if surveying[key]?.id == pending.id { surveying[key] = nil }
            return survey
        } catch {
            if Task.isCancelled {
                cancelledWaiter = true
            } else if surveying[key]?.id == pending.id {
                surveying[key] = nil
            }
            throw error
        }
    }

    private func releaseSurveyWaiter(key: String, id: UUID, cancelIfEmpty: Bool) {
        guard var current = surveying[key], current.id == id else { return }
        current.waiters = max(0, current.waiters - 1)
        if current.waiters == 0 {
            if cancelIfEmpty { current.task.cancel() }
            surveying[key] = nil
        } else {
            surveying[key] = current
        }
    }

    private func makeSurvey(_ account: Int, _ folder: IMAPFolder, key: String) async throws -> Survey {
        let session = sessions[account]
        guard try await session.status(folder).exists > 0 else { return .empty }
        let found = try await session.search(folder, days: window, .all, calendar: calendar)
        if found.uids.isEmpty { return .empty }
        guard found.uids.count <= Self.smallFolderLimit else { return .large }
        var envelopes = [UInt32: IMAPEnvelope]()
        for start in stride(from: 0, to: found.uids.count, by: Self.batchSize) {
            let batch = Array(found.uids[start..<min(start + Self.batchSize, found.uids.count)])
            for envelope in try await session.envelopes(folder, uids: batch, uidValidity: found.uidValidity).envelopes {
                envelopes[envelope.uid] = envelope
            }
        }
        surveyedEnvelopes[key] = envelopes
        return .small(uidValidity: found.uidValidity)
    }

    private func page(_ listing: Listing, key: String, account: Int, folder: IMAPFolder, token: String?,
                      filtered: Bool) async throws -> MailScan.Page {
        let batch = token.flatMap(Int.init) ?? 0
        let start = batch * Self.batchSize
        guard start < listing.uids.count else {
            listings[key] = nil
            return MailScan.Page(ids: [], nextToken: nil)
        }
        let uids = Array(listing.uids[start..<min(start + Self.batchSize, listing.uids.count)])
        let envelopes: [IMAPEnvelope]
        let skipped: Int
        let folderKey = Self.folderKey(account, folder)
        if surveys[folderKey] == .small(uidValidity: listing.uidValidity),
           let known = surveyedEnvelopes[folderKey], uids.allSatisfy({ known[$0] != nil }) {
            (envelopes, skipped) = (uids.compactMap { known[$0] }, 0)
        } else {
            (envelopes, skipped) = try await sessions[account].envelopes(folder, uids: uids, uidValidity: listing.uidValidity)
        }
        var ids = [String]()
        var headers = [MailTriage.Header]()
        for envelope in envelopes {
            if filtered {
                guard MailHeader.isBillingSubject(envelope.subject) || MerchantResolver.channel(forSender: envelope.from) != .direct
                else { continue }
            }
            let header = MailTriage.Header(id: envelope.scanID, sender: envelope.from, subject: envelope.subject,
                                           date: envelope.date, snippet: "", to: envelope.to)
            // The same Message-ID listed by two accounts (a message sent to both) stays with
            // the first that listed it: it is read from there, and the scan's order of listings
            // is fixed, so that account is the same in every scan. When that account is not
            // Gmail and a Gmail account lists it too, the Gmail one is remembered beside it:
            // only there can the email be opened (`linkAccount`).
            if let first = located[header.id] {
                if first.account != account, isGmail(account), !isGmail(first.account), gmailCopy[header.id] == nil {
                    gmailCopy[header.id] = account
                }
            } else {
                located[header.id] = Located(account: account, folder: folder, uidValidity: listing.uidValidity, uid: envelope.uid,
                                             header: header, hasMessageID: envelope.messageID != nil)
            }
            ids.append(header.id)
            headers.append(header)
        }
        let more = start + Self.batchSize < listing.uids.count
        if !more { listings[key] = nil }
        return MailScan.Page(ids: ids, headers: headers, nextToken: more ? String(batch + 1) : nil,
                             examined: envelopes.count + skipped)
    }

    /// One sender's mail in `period`, in every folder of every account, for a dive into older mail.
    /// The token is "folder.batch" over the accounts' folders in order.
    func listOlder(_ address: String, _ period: DateInterval, _ token: String?) async throws -> MailScan.Page {
        guard address.regexRange(#"\A[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.(?:[A-Za-z]{2,}|xn--[A-Za-z0-9\-]{2,})\z"#) != nil else {
            return MailScan.Page(ids: [], nextToken: nil)
        }
        let places = folders.enumerated().flatMap { account, list in list.map { (account, $0) } }
        let parts = (token ?? "0.0").split(separator: ".").compactMap { Int($0) }
        let index = parts.first ?? 0
        let batch = parts.count > 1 ? parts[1] : 0
        guard places.indices.contains(index) else { return MailScan.Page(ids: [], nextToken: nil) }
        let (account, folder) = places[index]
        let key = "older-\(address.lowercased())-\(period.start.timeIntervalSince1970)-\(period.end.timeIntervalSince1970)-\(index)"
        let listing: Listing
        if let cached = listings[key] {
            listing = cached
        } else {
            let result = try await sessions[account].search(folder, days: days(period), .from(address.lowercased()), calendar: calendar)
            listing = Listing(uids: result.uids, uidValidity: result.uidValidity, filtered: false)
            listings[key] = listing
        }
        var page = try await self.page(listing, key: key, account: account, folder: folder,
                                       token: batch == 0 ? nil : String(batch), filtered: false)
        if let next = page.nextToken {
            page.nextToken = "\(index).\(next)"
        } else if index + 1 < places.count {
            page.nextToken = "\(index + 1).0"
        }
        return page
    }

    /// Whole days covering `period`.
    private func days(_ period: DateInterval) -> Range<Date> {
        let lower = calendar.startOfDay(for: period.start)
        let endDay = calendar.startOfDay(for: period.end)
        let upper = endDay == period.end ? endDay : calendar.date(byAdding: .day, value: 1, to: endDay)!
        return lower..<max(upper, calendar.date(byAdding: .day, value: 1, to: lower)!)
    }

    // MARK: Messages

    func message(_ id: String, readAllPDFs: Bool) async throws -> (BillingMessage, Date) {
        guard let entry = located[id] else { throw EmailError.messageUnavailable }
        let content = try await sessions[entry.account].content(entry.folder, uid: entry.uid, uidValidity: entry.uidValidity,
                                                               readAllPDFs: readAllPDFs)
        let header = entry.header
        let messageID = entry.hasMessageID ? id : nil
        // PDF text and HTML are worked out away from the main actor.
        let message = await Task.detached(priority: .userInitiated) {
            EmailMIME.message(structure: content.structure, plan: content.plan, texts: content.texts, pdfs: content.pdfs,
                              subject: header.subject, sender: header.sender, recipient: header.to, messageID: messageID)
        }.value
        return (message, header.date)
    }

    /// Fetches a batch of messages by grouping requests per (account, folder, uidValidity),
    /// running batched IMAP BODYSTRUCTURE + BODY.PEEK fetches, and decoding MIME/PDF off-main.
    func fetchMessages(_ requests: [(id: String, readAllPDFs: Bool)]) async throws -> [String: Result<(BillingMessage, Date), Error>] {
        guard !requests.isEmpty else { return [:] }
        struct GroupKey: Hashable {
            let account: Int
            let folderName: [UInt8]
            let uidValidity: UInt32
        }
        struct GroupItem {
            let id: String
            let entry: Located
            let readAllPDFs: Bool
        }
        var results = [String: Result<(BillingMessage, Date), Error>]()
        var groups = [GroupKey: (folder: IMAPFolder, items: [GroupItem])]()
        var groupOrder = [GroupKey]()
        for request in requests {
            guard let entry = located[request.id] else {
                results[request.id] = .failure(EmailError.messageUnavailable)
                continue
            }
            let key = GroupKey(account: entry.account, folderName: entry.folder.name, uidValidity: entry.uidValidity)
            if groups[key] == nil {
                groupOrder.append(key)
                groups[key] = (entry.folder, [])
            }
            groups[key]!.items.append(GroupItem(id: request.id, entry: entry, readAllPDFs: request.readAllPDFs))
        }
        for key in groupOrder {
            try Task.checkCancellation()
            guard let group = groups[key] else { continue }
            let session = sessions[key.account]
            let fetched = try await session.contents(group.folder,
                                                     requests: group.items.map { ($0.entry.uid, $0.readAllPDFs) },
                                                     uidValidity: key.uidValidity)
            let toDecode: [(id: String, content: IMAPAccountSession.Content, header: MailTriage.Header, messageID: String?)] =
                group.items.compactMap { item in
                    guard let content = fetched[item.entry.uid] else {
                        results[item.id] = .failure(EmailError.messageUnavailable)
                        return nil
                    }
                    return (item.id, content, item.entry.header, item.entry.hasMessageID ? item.id : nil)
                }
            if !toDecode.isEmpty {
                let decoded = await Task.detached(priority: .userInitiated) {
                    toDecode.map { item -> (String, BillingMessage, Date) in
                        let message = EmailMIME.message(structure: item.content.structure, plan: item.content.plan,
                                                        texts: item.content.texts, pdfs: item.content.pdfs,
                                                        subject: item.header.subject, sender: item.header.sender,
                                                        recipient: item.header.to, messageID: item.messageID)
                        return (item.id, message, item.header.date)
                    }
                }.value
                for (id, message, date) in decoded {
                    results[id] = .success((message, date))
                }
            }
        }
        return results
    }
}
