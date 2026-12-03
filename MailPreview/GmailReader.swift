import Foundation
import CoreFoundation
import OSLog

struct GmailAPIError: LocalizedError {
    let status: Int
    let diagnosticReason: String

    init(status: Int, data: Data) {
        self.status = status
        struct Envelope: Decodable {
            struct Entry: Decodable {
                struct Detail: Decodable {
                    var reason: String?
                    var metadata: [String: String]?
                }
                var errors: [Detail]?
                var details: [Detail]?
            }
            var error: Entry?
        }
        let error = try? JSONDecoder().decode(Envelope.self, from: data).error
        let details = (error?.errors ?? []) + (error?.details ?? [])
        // Log only known machine-readable reasons. Google's free text can contain
        // project, account and resource identifiers.
        let reasons = Set(details.compactMap(\.reason).map { $0.replacingOccurrences(of: "_", with: "").lowercased() })
        let dailyQuota = details.contains {
            $0.metadata?["quota_limit"]?.localizedCaseInsensitiveContains("perday") == true
        }
        if dailyQuota || reasons.contains("dailylimitexceeded") { diagnosticReason = "dailyLimitExceeded" }
        else if !reasons.isDisjoint(with: ["insufficientpermissions", "accesstokenscopeinsufficient"]) { diagnosticReason = "insufficientPermissions" }
        else if reasons.contains("domainpolicy") { diagnosticReason = "domainPolicy" }
        else if !reasons.isDisjoint(with: ["accessnotconfigured", "servicedisabled"]) { diagnosticReason = "serviceDisabled" }
        else if reasons.contains("userratelimitexceeded") { diagnosticReason = "userRateLimitExceeded" }
        else if reasons.contains("ratelimitexceeded") { diagnosticReason = "rateLimitExceeded" }
        else if reasons.contains("quotaexceeded") { diagnosticReason = "quotaExceeded" }
        else if reasons.contains("autherror") { diagnosticReason = "authError" }
        else if reasons.contains("forbidden") { diagnosticReason = "forbidden" }
        else { diagnosticReason = "unspecified" }
    }

    var needsReconnect: Bool { status == 401 || (status == 403 && diagnosticReason == "insufficientPermissions") }

    var isRateLimited: Bool {
        guard diagnosticReason != "dailyLimitExceeded" else { return false }
        return status == 429 || (status == 403 && ["rateLimitExceeded", "userRateLimitExceeded", "quotaExceeded"].contains(diagnosticReason))
    }

    var canRetryLater: Bool { isRateLimited || diagnosticReason == "dailyLimitExceeded" || (500...599).contains(status) }

    var errorDescription: String? {
        if needsReconnect { return "Reconnect Gmail and grant read-only access to continue." }
        if isRateLimited { return "Gmail is limiting requests. Resume the scan in a few minutes." }
        switch (status, diagnosticReason) {
        case (_, "dailyLimitExceeded"): return "Obolo reached Google’s daily Gmail quota. Resume after the quota resets."
        case (403, "domainPolicy"): return "This Google account’s organization blocks Gmail access for Obolo."
        case (403, "serviceDisabled"): return "The Gmail API is disabled for Obolo’s Google Cloud project."
        case (403, _): return "Google refused this Gmail request (HTTP 403, \(diagnosticReason))."
        case (404, _): return "This message is no longer available in Gmail."
        case (500...599, _): return "Gmail is temporarily unavailable. Resume the scan in a few minutes."
        default: return "Gmail returned an error (HTTP \(status))."
        }
    }
}

/// Gmail quota units per request, per user and minute (Google's quota page, May 2026).
enum GmailQuota {
    static let perUserMinute = 6_000
    static let fullRead = 60
    static let headerRead = 20
    static let attachment = 20
    static let list = 5
    /// Average pacing floor in milliseconds per unit for quota ETA estimates.
    static let millisecondsPerUnit = 11
    /// Sliding 60-second budget with headroom below Google's 6,000 units/min per-user limit.
    static let windowBudget = 5_700
    /// Short-burst ceiling per second (headroom below Google's per-user/second burst limit).
    static let burstPerSecond = 240
    /// Minimum spacing between consecutive requests so concurrent callers never slam the API at once.
    static let minSpacingMilliseconds = 30
}

/// Sliding-window quota pacer: allows full bursts when recent usage is low (e.g. after on-device
/// LLM calls or at the start of a phase) while strictly guaranteeing we stay within both the
/// 60-second per-user quota and the 1-second burst cap.
private actor GmailRequestPacer {
    private var minuteWindow: [(at: ContinuousClock.Instant, units: Int)] = []
    private var secondWindow: [(at: ContinuousClock.Instant, units: Int)] = []
    private var lastScheduled: ContinuousClock.Instant?
    private(set) var charged = 0

    func wait(units: Int) async throws {
        charged += units
        let now = ContinuousClock.now
        var slot = lastScheduled.map { max(now, $0.advanced(by: .milliseconds(GmailQuota.minSpacingMilliseconds))) } ?? now
        let minuteSpan = Duration.seconds(60)
        let secondSpan = Duration.seconds(1)

        // Advance `slot` until adding `units` fits inside both the 60s and 1s sliding windows.
        while true {
            let minuteCutoff = slot.advanced(by: .seconds(-60))
            minuteWindow.removeAll { $0.at <= minuteCutoff }
            let minuteUsed = minuteWindow.reduce(0) { $0 + $1.units }
            if minuteUsed + units > GmailQuota.windowBudget {
                var excess = minuteUsed + units - GmailQuota.windowBudget
                var releaseAt = slot
                for entry in minuteWindow {
                    releaseAt = entry.at.advanced(by: minuteSpan)
                    excess -= entry.units
                    if excess <= 0 { break }
                }
                if releaseAt > slot { slot = releaseAt; continue }
            }

            let secondCutoff = slot.advanced(by: .seconds(-1))
            secondWindow.removeAll { $0.at <= secondCutoff }
            let secondUsed = secondWindow.reduce(0) { $0 + $1.units }
            if secondUsed + units > GmailQuota.burstPerSecond {
                var excess = secondUsed + units - GmailQuota.burstPerSecond
                var releaseAt = slot
                for entry in secondWindow {
                    releaseAt = entry.at.advanced(by: secondSpan)
                    excess -= entry.units
                    if excess <= 0 { break }
                }
                if releaseAt > slot { slot = releaseAt; continue }
            }
            break
        }

        minuteWindow.append((at: slot, units: units))
        secondWindow.append((at: slot, units: units))
        lastScheduled = slot
        if slot > ContinuousClock.now {
            try await ContinuousClock().sleep(until: slot)
        }
    }
}

struct GmailReader: Sendable {
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "studio.anguria.obolo.mailpreview", category: "GmailAPI")
    private let pacer = GmailRequestPacer()
    let token: @Sendable (Bool) async throws -> String
    let session: URLSession
    var onRetry: @Sendable (Int) async -> Void = { _ in }
    var sleepForRetry: @Sendable (Int) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }

    init(session: URLSession = URLSession(configuration: .ephemeral),
         token: @escaping @Sendable (Bool) async throws -> String) {
        self.token = token
        self.session = session
    }

    struct Page: Decodable {
        struct Item: Decodable { let id: String }
        let messages: [Item]?
        let nextPageToken: String?
        /// Gmail's estimate of the whole result set, on every page.
        var resultSizeEstimate: Int? = nil
    }

    func account() async throws -> String {
        struct Profile: Decodable { let emailAddress: String }
        let profile: Profile = try await get(["profile"], ["fields": "emailAddress"])
        return profile.emailAddress
    }

    /// Each scope is one Gmail query. Scopes overlap by design; callers dedupe message ids.
    enum SearchScope: Hashable, CaseIterable, Sendable {
        /// Recent window. Subjects naming a payment or a billing document.
        case billing
        /// Recent window. Subjects naming a subscription, renewal, membership or trial.
        case subscriptions
        /// Recent window. Subjects naming a cancellation, expiry, refund or price change.
        case lifecycle
        /// Recent window. Billing attachments by file name.
        case billingAttachments
        /// Recent window. Receipt phrases in the body, split so no query holds too many phrases.
        case receiptPhrases(part: Int)
        case googlePlay, payPal
        /// App stores and merchant-of-record processors other than Google Play and PayPal.
        case merchantOfRecord
        /// Extended window. Contract, mandate or membership documents under any subject.
        case enrolmentDocuments
        /// Extended window. A welcome or membership subject with a stated billing cadence in the body.
        case enrolmentWelcome(part: Int)
        /// Extended window. Mandate and direct-debit confirmations, by subject.
        case enrolmentMandates

        static var recentBilling: [Self] {
            [.billing, .subscriptions, .lifecycle, .billingAttachments] + Terms.receiptPhrases.indices.map { .receiptPhrases(part: $0) }
        }
        /// Sign-ups for plans that never send receipts: gyms, insurance, utilities on direct debit.
        static var enrolment: [Self] {
            [.enrolmentDocuments] + Terms.cadences.indices.map { .enrolmentWelcome(part: $0) } + [.enrolmentMandates]
        }
        static var allCases: [Self] { recentBilling + [.googlePlay, .payPal, .merchantOfRecord] + enrolment }

        /// Enrolment mail often attaches its contract as "document.pdf": read every PDF.
        var readsAllPDFs: Bool {
            switch self {
            case .enrolmentDocuments, .enrolmentWelcome, .enrolmentMandates: true
            default: false
            }
        }

        /// Most results a scope can plausibly return per month of its window. A query Gmail
        /// silently degenerated into match-all returns far more.
        fileprivate var plausiblePerMonth: (base: Int, perMonth: Int) {
            switch self {
            case .billing, .subscriptions, .lifecycle, .billingAttachments, .receiptPhrases: (0, 300)
            case .googlePlay, .payPal, .merchantOfRecord: (0, 200)
            case .enrolmentDocuments, .enrolmentWelcome, .enrolmentMandates: (50, 5)
            }
        }
    }

    /// The most results `scope` can plausibly have over `period`.
    static func plausibleResultLimit(scope: SearchScope, in period: DateInterval) -> Int {
        let months = max(1, Int((period.duration / (30.44 * 86_400)).rounded(.up)))
        let limit = scope.plausiblePerMonth
        return limit.base + limit.perMonth * months
    }

    /// Call after the first page of each (scope, interval). True means the query probably
    /// degenerated: skip the scope and log it rather than read thousands of unrelated messages.
    static func isImplausible(_ page: Page, scope: SearchScope, in period: DateInterval) -> Bool {
        (page.resultSizeEstimate ?? 0) > plausibleResultLimit(scope: scope, in: period)
    }

    /// The entry of `MerchantResolver.intermediarySenders` a From header belongs to: the exact
    /// address, or the domain and its subdomains. Display names are ignored.
    static func paymentIntermediary(forSender sender: String) -> (sender: String, channel: MailEvidence.Channel)? {
        guard let address = MerchantResolver.parseSender(sender)?.address else { return nil }
        let host = String(address.split(separator: "@").last ?? "")
        return MerchantResolver.intermediarySenders.first { entry in
            entry.sender.contains("@") ? address == entry.sender : host == entry.sender || host.hasSuffix("." + entry.sender)
        }
    }

    /// Gmail does not document a query length limit; long OR lists are known to fail or be
    /// cut. Every query stays under this many characters, date bounds included.
    static let maxQueryLength = 1_000
    /// An OR group of about 26 quoted phrases was seen to match a whole mailbox; 16 worked.
    /// No query holds more than this many quoted phrases, subject phrases included.
    static let maxQuotedPhrases = 12

    static func query(in period: DateInterval, scope: SearchScope = .billing) -> String {
        let bounds = "after:\(Int(period.start.timeIntervalSince1970) - 1) before:\(Int(period.end.timeIntervalSince1970)) -in:sent -in:drafts"
        func senders(_ channels: Set<MailEvidence.Channel>) -> [String] {
            MerchantResolver.intermediarySenders.filter { channels.contains($0.channel) }.map { "from:" + $0.sender }
        }
        // Gmail's brace operator treats its operands as alternatives.
        func anyOf(_ terms: [String]) -> String { "{\(terms.joined(separator: " "))}" }
        switch scope {
        case .googlePlay: return "\(bounds) \(senders([.googlePlay]).joined(separator: " "))"
        case .payPal: return "\(bounds) \(anyOf(senders([.payPal])))"
        case .merchantOfRecord: return "\(bounds) \(anyOf(senders([.appStore, .processor])))"
        case .billing: return "\(bounds) \(anyOf(Terms.payments))"
        case .subscriptions: return "\(bounds) \(anyOf(Terms.subscriptions))"
        case .lifecycle: return "\(bounds) \(anyOf(Terms.lifecycle))"
        case .billingAttachments: return "\(bounds) \(anyOf(Terms.attachments))"
        case .receiptPhrases(let part): return "\(bounds) \(anyOf(Terms.receiptPhrases[part]))"
        case .enrolmentDocuments: return "\(bounds) \(anyOf(Terms.contractDocuments))"
        case .enrolmentWelcome(let part): return "\(bounds) \(anyOf(Terms.welcomeSubjects)) \(anyOf(Terms.cadences[part]))"
        case .enrolmentMandates: return "\(bounds) \(anyOf(Terms.mandateSubjects))"
        }
    }

    // English, Italian, French, German, Spanish, Dutch and Portuguese. Gmail matches whole
    // words, so German compounds and accented spellings that mail often drops are listed.
    private enum Terms {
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
            // A recurring commitment stated in a sign-up confirmation with a neutral subject
            // ("Your new plan"). Newsletter footers ("manage your subscription") are left out.
            "automatically renew", "automatically renews", "renews automatically", "auto-renewing subscription",
            "successfully subscribed", "authorize us to charge",
            "si rinnova automaticamente", "si rinnoverà automaticamente", "se renouvelle automatiquement",
            "verlängert sich automatisch", "se renueva automáticamente", "wordt automatisch verlengd", "renova automaticamente",
        ]), size: GmailReader.maxQuotedPhrases)

        // Contracts, policies and mandates arrive under any subject ("Thanks for joining us!").
        static let contractDocuments = files("""
            contract contracts contratto contrat vertrag contrato overeenkomst agreement \
            mandate mandat mandato sepa lastschriftmandat \
            membership lidmaatschap lidmaatschapsovereenkomst mitgliedschaft mitgliedsvertrag adhesion adesione
            """)
        // A welcome subject alone matches every newsletter. A stated price cadence in the
        // body marks a paid plan; no attachment or mandate wording is required.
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
        ]), size: GmailReader.maxQuotedPhrases - 2)
        // Words that mean a direct debit on their own. "Mandato", "mandat", "incasso" and
        // "prélèvement" are everyday words ("mandato del sindaco", "incasso record") and count only
        // in a direct-debit phrase; a phrase holding "sepa" is already matched by the word.
        static let mandateSubjects = subjects("""
            sepa lastschrift lastschriftmandat einzugsermächtigung domiciliazione domiciliación domiciliacion machtiging
            """) + phrases(["direct debit", "addebito diretto", "mandato di addebito", "mandat de prélèvement", "mandat de prelevement",
                            "prélèvement automatique", "prelevement automatique", "automatische incasso", "adeudo directo",
                            "débito direto", "débito em conta", "débito automático"], subject: true)

        /// Splits `items` into the fewest groups of at most `size`, as even as possible.
        static func chunked(_ items: [String], size: Int) -> [[String]] {
            let groups = (items.count + size - 1) / size
            let per = (items.count + groups - 1) / groups
            return stride(from: 0, to: items.count, by: per).map { Array(items[$0..<min($0 + per, items.count)]) }
        }
    }

    func page(in period: DateInterval, scope: SearchScope = .billing, token pageToken: String?) async throws -> Page {
        var query = ["q": Self.query(in: period, scope: scope), "maxResults": "100", "fields": "messages(id),nextPageToken,resultSizeEstimate"]
        query["pageToken"] = pageToken
        return try await get(["messages"], query)
    }

    /// One sender's mail in `period`: the older history of a series that became a suggestion.
    /// Optional `subjectGroups` restricts the search to subjects matching at least one group's
    /// invariant keywords, avoiding hundreds of unrelated newsletters/alerts from the same sender.
    func page(from address: String, in period: DateInterval, subjectGroups: [[String]] = [], token pageToken: String?) async throws -> Page {
        guard let query = Self.olderQuery(from: address, in: period, subjectGroups: subjectGroups) else {
            return Page(messages: [], nextPageToken: nil, resultSizeEstimate: 0)
        }
        var items = ["q": query, "maxResults": "100", "fields": "messages(id),nextPageToken,resultSizeEstimate"]
        items["pageToken"] = pageToken
        return try await get(["messages"], items)
    }

    /// `from:` one plain address within `period`. Nil for anything that is not a plain address,
    /// so nothing else can enter the query.
    static func olderQuery(from address: String, in period: DateInterval) -> String? {
        olderQuery(from: address, in: period, subjectGroups: [])
    }

    /// `from:` one plain address within `period`, optionally constrained by invariant subject keyword
    /// groups (OR across groups, AND within each group). Unsafe tokens are stripped; if none remain
    /// or the clause would exceed `maxQueryLength`, falls back to the plain sender query.
    static func olderQuery(from address: String, in period: DateInterval, subjectGroups: [[String]]) -> String? {
        guard address.regexRange(#"\A[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}\z"#) != nil else { return nil }
        let base = "from:\(address.lowercased()) after:\(Int(period.start.timeIntervalSince1970) - 1) before:\(Int(period.end.timeIntervalSince1970)) -in:sent -in:drafts"
        let sanitized: [[String]] = subjectGroups.prefix(4).compactMap { group in
            let words = group.map { $0.lowercased() }.filter { word in
                word.count >= 3 && word.count <= 32 && word.allSatisfy(\.isLetter)
            }.prefix(3)
            return words.isEmpty ? nil : Array(words)
        }
        var unique = [[String]]()
        for group in sanitized where !unique.contains(group) { unique.append(group) }
        guard !unique.isEmpty else { return base }
        let filter: String
        if unique.count == 1 {
            filter = unique[0].map { "subject:\($0)" }.joined(separator: " ")
        } else if unique.allSatisfy({ $0.count == 1 }) {
            filter = "{\(unique.map { "subject:\($0[0])" }.joined(separator: " "))}"
        } else {
            let clauses = unique.map { group in
                group.count == 1 ? "subject:\(group[0])" : "(\(group.map { "subject:\($0)" }.joined(separator: " ")))"
            }
            filter = "(\(clauses.joined(separator: " OR ")))"
        }
        let combined = "\(base) \(filter)"
        return combined.count <= maxQueryLength ? combined : base
    }

    struct MessageHeader: Sendable, Identifiable, Hashable {
        let id: String
        let sender: String
        let subject: String
        let date: Date
        let snippet: String
        /// To header. Used only to recognise the mailbox owner's own name.
        var to: String = ""
    }

    /// From, To, Subject, date and snippet of one message at a third of the cost of a full read.
    func header(_ id: String) async throws -> MessageHeader {
        struct Raw: Decodable {
            struct Headers: Decodable { let headers: [Payload.Header]? }
            let internalDate: String
            let snippet: String?
            let payload: Headers?
        }
        let raw: Raw = try await get(["messages", id], [
            URLQueryItem(name: "format", value: "metadata"),
            URLQueryItem(name: "metadataHeaders", value: "From"),
            URLQueryItem(name: "metadataHeaders", value: "Subject"),
            URLQueryItem(name: "metadataHeaders", value: "Date"),
            URLQueryItem(name: "metadataHeaders", value: "To"),
        ])
        guard let milliseconds = Double(raw.internalDate) else { throw FinderError("Gmail returned a message without its date.") }
        func value(_ name: String) -> String {
            raw.payload?.headers?.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value ?? ""
        }
        return MessageHeader(id: id, sender: value("From"), subject: value("Subject"),
                             date: Date(timeIntervalSince1970: milliseconds / 1000), snippet: raw.snippet ?? "", to: value("To"))
    }

    /// Quota units this reader has spent, retries included.
    func chargedUnits() async -> Int { await pacer.charged }

    static func quotaCost(path: [String], query: [URLQueryItem]) -> (operation: String, units: Int) {
        if path.contains("attachments") { return ("attachments.get", GmailQuota.attachment) }
        if path.count == 2 {
            let format = query.first { $0.name == "format" }?.value
            return ("messages.get", ["metadata", "minimal"].contains(format) ? GmailQuota.headerRead : GmailQuota.fullRead)
        }
        if path.first == "messages" { return ("messages.list", GmailQuota.list) }
        return ("profile", 1)
    }

    struct Payload: Decodable {
        struct Header: Decodable { let name: String; let value: String }
        struct Body: Decodable { let data: String?; let attachmentId: String?; let size: Int? }
        let mimeType: String
        let filename: String?
        let headers: [Header]?
        let body: Body?
        let parts: [Payload]?

        func header(_ name: String) -> String {
            headers?.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value ?? ""
        }
    }

    struct Message: Decodable {
        let internalDate: String
        let payload: Payload
        let snippet: String?
    }

    private struct MessageContent {
        struct PendingPDF {
            let attachmentID: String
            let declaredPDF: Bool
        }
        let allPDFs: Bool
        let isGooglePlay: Bool
        let isPayPal: Bool
        var pdfCount = 0
        var pdfCharacters = 0
        var sections = [String]()
        var playSKUs = Set<String>()
        var pendingPDFs = [PendingPDF]()
    }

    /// `readAllPDFs` reads up to three PDFs whatever their names, for enrolment scopes.
    /// Otherwise only PDFs named as billing or contract documents are read — and network
    /// attachment downloads are skipped when the text/HTML body already prints a clear total
    /// (saving 20 quota units per attachment on Stripe/SaaS receipts).
    func message(_ id: String, readAllPDFs: Bool = false) async throws -> (BillingMessage, Date) {
        let raw: Message = try await get(["messages", id], ["format": "full"])
        guard let milliseconds = Double(raw.internalDate) else { throw FinderError("Gmail returned a message without its date.") }
        let subject = raw.payload.header("Subject")
        let sender = raw.payload.header("From")
        var parts = MessageContent(allPDFs: readAllPDFs,
                                   isGooglePlay: PlayReceipt.isPlaySender(sender),
                                   isPayPal: MerchantResolver.channel(forSender: sender) == .payPal)
        var text = try await content(of: raw.payload, messageID: id, collected: &parts)
        let skipNetworkPDFs = !readAllPDFs && (parts.isGooglePlay || parts.isPayPal || Self.bodyAlreadyHasTotal(text))
        if !skipNetworkPDFs && !parts.pendingPDFs.isEmpty {
            var pdfTexts = [String]()
            for pending in parts.pendingPDFs where parts.pdfCount < 3 {
                try Task.checkCancellation()
                let item: Payload.Body = try await get(["messages", id, "attachments", pending.attachmentID])
                guard let encoded = item.data, let bytes = Self.base64URL(encoded),
                      pending.declaredPDF || MailReader.looksLikePDF(bytes) else { continue }
                parts.pdfCount += 1
                let extracted = MailReader.pdfText(bytes) ?? ""
                parts.pdfCharacters += extracted.count
                if !extracted.isEmpty {
                    parts.sections.append(extracted)
                    pdfTexts.append(extracted)
                }
            }
            if !pdfTexts.isEmpty {
                let joined = pdfTexts.joined(separator: "\n")
                text = text.isEmpty ? joined : text + "\n" + joined
            }
        }
        let fallback = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? (raw.snippet ?? "") : text
        return (BillingMessage(subject: subject, sender: sender,
                               body: fallback, source: "", receiptSections: parts.sections.isEmpty ? nil : parts.sections,
                               playSKU: parts.playSKUs.count == 1 ? parts.playSKUs.first : nil,
                               pdfCount: parts.pdfCount, pdfCharacters: parts.pdfCharacters),
                Date(timeIntervalSince1970: milliseconds / 1000))
    }

    /// True when the email body already prints a currency-marked amount on a labelled total/paid/due line,
    /// so downloading attached PDF copies (e.g., Stripe invoice.pdf + receipt.pdf) adds no new amount.
    static func bodyAlreadyHasTotal(_ body: String) -> Bool {
        let totalLine = #"(?i)\b(?:amount paid|total paid|amount due|total due|total charged|grand total|total|totale|importo pagato|importo totale|totale da pagare|montant pay[ée]|total pay[ée]|gesamtbetrag|rechnungsbetrag|zahlbetrag|importe pagado|totaal betaald|valor pago)\b"#
        let lines = body.components(separatedBy: .newlines)
        for index in lines.indices {
            let line = lines[index]
            guard line.matchesRegex(totalLine) else { continue }
            if !amounts(in: line).isEmpty { return true }
            if index + 1 < lines.count, !amounts(in: lines[index + 1]).isEmpty { return true }
        }
        return false
    }

    private func content(
        of part: Payload, messageID: String, collected: inout MessageContent
    ) async throws -> String {
        try Task.checkCancellation()
        let type = part.mimeType.lowercased()
        if let parts = part.parts, type.hasPrefix("multipart/") {
            if type == "multipart/alternative" {
                // Each alternative still goes to `receiptSections` on its own, for the parsers.
                var preferred = ""
                for child in parts.sorted(by: { ($0.mimeType == "text/plain" ? 0 : 1) < ($1.mimeType == "text/plain" ? 0 : 1) }) {
                    let text = try await content(
                        of: child, messageID: messageID, collected: &collected
                    )
                    if preferred.isEmpty {
                        preferred = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    } else {
                        preferred = Self.mergeAlternative(preferred, text)
                    }
                }
                return preferred
            }
            var sections = [String]()
            for child in parts {
                let text = try await content(
                    of: child, messageID: messageID, collected: &collected
                )
                if !text.isEmpty { sections.append(text) }
            }
            return sections.joined(separator: "\n")
        }
        let filename = part.filename ?? ""
        // Invoices often arrive as application/octet-stream (or another generic type) under a
        // .pdf name: the name decides, and the bytes must then really be a PDF.
        let declaredPDF = MailReader.pdfTypes.contains(type)
        let isPDF = (declaredPDF || MailReader.hasPDFName(filename)) && (collected.pdfCount + collected.pendingPDFs.count) < 3 &&
            (collected.allPDFs || MailReader.isBillingDocument(filename))
        guard isPDF || (filename.isEmpty && ["text/plain", "text/html"].contains(type)),
              let body = part.body, (body.size ?? 0) <= 8_000_000 else { return "" }
        let encoded: String?
        if let data = body.data, !data.isEmpty {
            encoded = data
        } else if let attachment = body.attachmentId {
            if isPDF {
                collected.pendingPDFs.append(.init(attachmentID: attachment, declaredPDF: declaredPDF))
                return ""
            }
            let item: Payload.Body = try await get(["messages", messageID, "attachments", attachment])
            encoded = item.data
        } else { return "" }
        guard let encoded, let bytes = Self.base64URL(encoded) else { return "" }
        let text: String
        if isPDF {
            guard declaredPDF || MailReader.looksLikePDF(bytes) else { return "" }
            collected.pdfCount += 1
            text = MailReader.pdfText(bytes) ?? ""
            collected.pdfCharacters += text.count
        } else {
            let decoded = Self.decodeText(bytes, contentType: part.header("Content-Type"))
            if collected.isGooglePlay, let sku = PlayReceipt.productSKU(in: decoded) {
                collected.playSKUs.insert(sku)
            }
            text = type == "text/html" ? Self.renderHTML(decoded) : decoded
        }
        if !text.isEmpty { collected.sections.append(text) }
        return text
    }

    /// The body for a plain-text part with another alternative of the same mail (rendered HTML).
    /// Plain parts are hard-wrapped and HTML puts each table cell on its own line, so presence is
    /// judged on wrap-insensitive text. A plain part without a single amount while the other has
    /// one is a stub ("view your receipt online"): the other is appended whole. Otherwise a line of
    /// the other part qualifies when the plain part lacks it and it carries a receipt detail, an
    /// amount or a date the plain part lacks. What is appended stays a readable run: every missing
    /// line from the first qualifying line to the last, in the other part's order (so labels such
    /// as "Tax" between values stay), plus the missing line just before the first one when that
    /// first one is a bare value ("Next billing date" before "4 January 2027").
    static func mergeAlternative(_ plain: String, _ other: String) -> String {
        let plainAmounts = amounts(in: plain)
        if plainAmounts.isEmpty && !amounts(in: other).isEmpty {
            return plain + "\n" + other.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // Built once: the plain part's wrap-insensitive words with where each occurs, its lines
        // for an O(1) fast path, its amounts and dates.
        let words = comparable(plain).split(separator: " ").map(String.init)
        var positions = [String: [Int]]()
        for (offset, word) in words.enumerated() { positions[word, default: []].append(offset) }
        let plainLines = Set(plain.components(separatedBy: .newlines).map(comparable))
        let plainDates = dates(in: plain)
        // The key's words occur consecutively in the plain part: checked from its rarest word.
        func present(_ key: String) -> Bool {
            if plainLines.contains(key) { return true }
            let needle = key.split(separator: " ").map(String.init)
            var rarest = 0, fewest = Int.max
            for (offset, word) in needle.enumerated() {
                let count = positions[word]?.count ?? 0
                if count == 0 { return false }
                if count < fewest { (rarest, fewest) = (offset, count) }
            }
            return positions[needle[rarest]]!.contains { position in
                let start = position - rarest
                guard start >= 0, start + needle.count <= words.count else { return false }
                return needle.indices.allSatisfy { words[start + $0] == needle[$0] }
            }
        }
        struct Row { let line: String; let missing: Bool; let qualifies: Bool }
        var rows = [Row](), seen = Set<String>()
        for raw in other.components(separatedBy: .newlines) {
            let line = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let key = comparable(line)
            guard !key.isEmpty else { continue }
            guard !present(key), seen.insert(key).inserted else {
                rows.append(Row(line: line, missing: false, qualifies: false))
                continue
            }
            let qualifies = !amounts(in: line).subtracting(plainAmounts).isEmpty ||
                !dates(in: line).subtracting(plainDates).isEmpty || hasReceiptDetail(line)
            rows.append(Row(line: line, missing: true, qualifies: qualifies))
        }
        guard let first = rows.firstIndex(where: \.qualifies), let last = rows.lastIndex(where: \.qualifies) else { return plain }
        var start = first
        if first > 0, rows[first - 1].missing, isBareValue(rows[first].line), isShortLabel(rows[first - 1].line) { start = first - 1 }
        let added = rows[start...last].filter(\.missing).map(\.line)
        return plain + "\n" + added.joined(separator: "\n")
    }

    /// Only amounts and dates, no words of its own.
    private static func isBareValue(_ line: String) -> Bool {
        var rest = line
        for regex in [amountPattern, datePattern] {
            rest = regex.stringByReplacingMatches(in: rest, range: NSRange(rest.startIndex..., in: rest), withTemplate: " ")
        }
        return !rest.contains(where: \.isLetter)
    }

    /// A few words with no digits: "Next billing date", "Tax", "Renews on".
    private static func isShortLabel(_ line: String) -> Bool {
        line.count <= 40 && !line.contains(where: \.isNumber) && line.split(separator: " ").count <= 5
    }

    /// Lowercased, diacritics folded, invisible characters removed, every run of anything but
    /// letters and digits one space: wrapping, spacing and punctuation do not matter.
    static func comparable(_ text: String) -> String {
        let visible = text.unicodeScalars.filter { !["\u{200B}", "\u{200C}", "\u{200D}", "\u{2060}", "\u{FEFF}", "\u{00AD}"].contains($0) }
        let folded = String(String.UnicodeScalarView(visible)).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        return folded.split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }

    private static let amountPattern = try! NSRegularExpression(pattern: #"(?i)(?:[€$£¥]|\b(?:eur|usd|gbp|chf|sek|nok|dkk|pln|brl|cad|aud)\b)\s?\d[\d.,\x{00A0}]*\d|\d(?:[\d.,\x{00A0}]*\d)?\s?(?:[€$£¥]|\b(?:eur|usd|gbp|chf|sek|nok|dkk|pln|brl|cad|aud)\b)"#)
    private static let datePattern = try! NSRegularExpression(pattern: #"(?i)\b\d{4}-\d{2}-\d{2}\b|\b\d{1,2}[./-]\d{1,2}[./-]\d{2,4}\b|\b\d{1,2}\.?\s+\p{L}{3,10}\.?\s+\d{4}\b|\b\p{L}{3,10}\.?\s+\d{1,2},?\s+\d{4}\b"#)

    /// Amounts next to a currency sign or code, as their digits ("19,99 €" and "€19.99" agree).
    static func amounts(in text: String) -> Set<String> {
        Set(matches(amountPattern, in: text).map { String($0.filter(\.isNumber)) }.filter { !$0.isEmpty })
    }

    /// Numeric and spelled-out dates, compared as wrap-insensitive text.
    static func dates(in text: String) -> Set<String> {
        Set(matches(datePattern, in: text).map(comparable))
    }

    private static func matches(_ regex: NSRegularExpression, in text: String) -> [String] {
        regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range, in: text).map { String(text[$0]) } }
    }

    /// A line of an HTML alternative worth keeping when the plain-text part lacks it:
    /// recurring terms or a settled amount.
    static func hasReceiptDetail(_ line: String) -> Bool {
        line.regexRange(recurringTerms) != nil ||
            line.regexRange(settledAmount) != nil
    }

    private static let recurringTerms = #"(?i)\b(subscriptions?|membership|renew(?:s|ed|al)?|trials?|monthly|yearly|annual(?:ly)?|weekly|recurring|per (?:month|year)|every (?:month|year)|each (?:month|year)|auto.?renew\w*)\b|\b(abbonament|rinnov|mensil|annua|abonnement|renouvel|mensuel|annuel|résili|prélèvement récurrent|verlänger|monatlich|jährlich)\w*|/\s*(mo|yr)\b"#
    private static let settledAmount = #"(?i)\b(?:amount paid|total paid|payment received|you paid|importo pagato|totale pagato|montant payé)\b"#

    private static func decodeText(_ bytes: Data, contentType: String) -> String {
        let declared = contentType.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        let charset = declared.first { $0.lowercased().hasPrefix("charset=") }.map {
            String($0.dropFirst(8)).trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
        }
        let cf = charset.map { CFStringConvertIANACharSetNameToEncoding($0 as CFString) } ?? kCFStringEncodingInvalidId
        let encoding = cf == kCFStringEncodingInvalidId ? String.Encoding.utf8 :
            String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
        return String(data: bytes, encoding: encoding) ?? String(decoding: bytes, as: UTF8.self)
    }

    private static func renderHTML(_ string: String) -> String {
        // Render text only. Email markup is never loaded in a browser or web view.
        let stripped = string.replacingRegex(#"(?is)<(script|style|head)\b[^>]*>.*?</\1\s*>"#, with: "")
            .replacingRegex(#"(?i)</?(?:br|div|p|tr|li|h[1-6])\b[^>]*>"#, with: "\n")
            .replacingRegex("<[^>]*>", with: " ")
        return MailHTML.decodeEntities(stripped)
    }

    static func base64URL(_ value: String) -> Data? {
        let text = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        return Data(base64Encoded: text + String(repeating: "=", count: (4 - text.utf8.count % 4) % 4))
    }

    private func get<T: Decodable>(_ path: [String], _ query: [String: String] = [:]) async throws -> T {
        try await get(path, query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) })
    }

    private func get<T: Decodable>(_ path: [String], _ query: [URLQueryItem]) async throws -> T {
        var url = URL(string: "https://gmail.googleapis.com/gmail/v1/users/me")!
        for segment in path {
            guard !segment.isEmpty, segment.regexRange(#"^[a-zA-Z0-9_-]+$"#) != nil
            else { throw FinderError("Gmail returned an invalid resource identifier.") }
            url.append(path: segment)
        }
        url.append(queryItems: query)
        let (operation, units) = Self.quotaCost(path: path, query: query)

        var retries = 0
        var attemptedRefresh = false
        var forceRefresh = false
        while true {
            try Task.checkCancellation()
            try await pacer.wait(units: units)
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
            request.setValue("Bearer " + (try await token(forceRefresh)), forHTTPHeaderField: "Authorization")
            forceRefresh = false
            let (data, response) = try await session.data(for: request)
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            if (200..<300).contains(status) { return try JSONDecoder().decode(T.self, from: data) }
            let failure = GmailAPIError(status: status, data: data)
            Self.log.notice("Gmail \(operation, privacy: .public) returned HTTP \(status), reason \(failure.diagnosticReason, privacy: .public).")
            if status == 401 && !attemptedRefresh {
                attemptedRefresh = true
                forceRefresh = true
                continue
            }
            guard (failure.isRateLimited || (500...599).contains(status)), retries < 7 else { throw failure }
            let serverDelay = Self.retryDelay(http?.value(forHTTPHeaderField: "Retry-After"))
            guard serverDelay <= 120 else { throw failure }
            let seconds = max(serverDelay, (1 << retries) + Int.random(in: 0...1))
            retries += 1
            await onRetry(seconds)
            try await sleepForRetry(seconds)
            try Task.checkCancellation()
            await onRetry(0)
        }
    }

    private static func retryDelay(_ header: String?) -> Int {
        guard let header else { return 0 }
        if let seconds = Int(header) { return max(0, seconds) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .gmt
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let date = formatter.date(from: header) else { return 0 }
        return max(0, Int(ceil(date.timeIntervalSinceNow)))
    }
}
