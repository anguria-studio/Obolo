import Foundation
import NaturalLanguage
import OboloCore
import Synchronization

/// Reduces one fully read message to `MailEvidence`. PayPal and Google Play mail goes to
/// their parsers. Everything else is read by the on-device model, whose answer is only a
/// proposal: every field is checked against the message text before it becomes evidence.
enum MailExtraction {
    /// One event as the model proposes it, values as printed. Plain values so the
    /// verification step can be exercised without the model.
    struct RawEvent: Sendable, Equatable {
        var merchant: String
        var product: String? = nil
        var kind: MailEvidence.Kind
        var amount: String? = nil
        var currency: String? = nil
        var cycle: BillingCycle? = nil
        var nextChargeDate: String? = nil
        var accessEndDate: String? = nil
        /// Whether the message confirms the money already moved. Nil when unknown.
        var paid: Bool? = nil
        /// Whether the model calls the amount a first-period or promotional price.
        var introductory: Bool = false
    }

    /// A message as readable lines plus what verification needs to know about it.
    struct Document: Sendable {
        let subject: String
        let sender: String
        let date: Date
        let messageID: String
        let channel: MailEvidence.Channel
        /// Readable text of the body, MIME sections and billing PDFs, links removed, without repeated sections.
        let lines: [String]
        /// Raw sections for the deterministic receipt reader.
        let sections: [String]
        /// ISO 639-1 code of the dominant language, "und" when unknown.
        let language: String
        /// The To header of the raw source: the reader, never the merchant.
        let recipient: String?
        /// Readable lines of the attached billing PDFs: the reader's own documents.
        let attachmentLines: [String]
        /// Precomputed folded subject and lines to avoid re-folding across repeated rule checks.
        let foldedSubject: String
        let foldedLines: [String]
        let footerIndices: Set<Int>

        final class Cache: @unchecked Sendable {
            private let lock = Mutex<Storage>(Storage())
            struct Storage {
                var occurrences: [Occurrence]?
                var invitations: Set<Int>?
                var billingText: String?
            }
            func occurrences(_ compute: () -> [Occurrence]) -> [Occurrence] {
                if let cached = lock.withLock({ $0.occurrences }) { return cached }
                let value = compute()
                lock.withLock { $0.occurrences = value }
                return value
            }
            func invitations(_ compute: () -> Set<Int>) -> Set<Int> {
                if let cached = lock.withLock({ $0.invitations }) { return cached }
                let value = compute()
                lock.withLock { $0.invitations = value }
                return value
            }
            func billingText(_ compute: () -> String) -> String {
                if let cached = lock.withLock({ $0.billingText }) { return cached }
                let value = compute()
                lock.withLock { $0.billingText = value }
                return value
            }
        }
        let cache = Cache()

        init(_ message: BillingMessage, date: Date, messageID: String, channel: MailEvidence.Channel? = nil) {
            subject = MailExtraction.readable(message.subject).replacingOccurrences(of: "\n", with: " ")
            sender = message.sender
            self.date = date
            self.messageID = messageID
            self.channel = channel ?? MerchantResolver.channel(forSender: message.sender)
            let header: String
            if let split = message.source.range(of: "\r\n\r\n") ?? message.source.range(of: "\n\n") {
                header = String(message.source[..<split.lowerBound])
            } else {
                header = message.source
            }
            recipient = message.recipient ?? MailExtraction.firstMatch(#"(?im)^to:[ \t]*([^\r\n]+)"#, in: header)?[1]
            let pdfs = message.pdfTexts ?? MailReader.invoiceText(in: message.source)
            attachmentLines = pdfs.flatMap { MailExtraction.readableLines($0) }
            sections = (message.receiptSections ?? [message.body]) + pdfs
            lines = MailExtraction.uniqueLines(of: [message.body] + (message.receiptSections ?? []) + pdfs)
            let folded = lines.map(MailExtraction.fold)
            foldedSubject = MailExtraction.fold(subject)
            foldedLines = folded
            footerIndices = Set(folded.indices.filter { MailExtraction.isFooterFolded(folded[$0]) })
            let kept = lines
            let recognizer = NLLanguageRecognizer()
            recognizer.processString(([subject] + kept.prefix(60)).joined(separator: "\n"))
            language = recognizer.dominantLanguage?.rawValue ?? "und"
        }

        var text: String { lines.joined(separator: "\n") }

        var allOccurrences: [Occurrence] {
            cache.occurrences { MailExtraction.occurrences(in: lines) }
        }

        var invitationIndices: Set<Int> {
            cache.invitations { Set(foldedLines.indices.filter { MailExtraction.isInvitationFolded(foldedLines[$0]) }) }
        }
    }

    /// Lowercased, diacritics folded, every run of non-alphanumerics one space: text compared whatever its wrapping.
    static func comparable(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingRegex(#"[^\p{L}\p{N}]+"#, with: " ")
            .trimmingCharacters(in: .whitespaces)
    }

    /// The readable lines of every alternative, each said once. Gmail repeats the body as sections, HTML repeats the
    /// plain part re-wrapped, a PDF repeats the body. A line of at least 12 characters is known when its words occur,
    /// in order and whole, in the text kept so far. A run of short lines (labels, amounts) is dropped only when every
    /// line of it is known and it sits between known lines, so a label stays with a new amount. A part whose lines are
    /// 80% known is a twin: only what it adds is kept.
    static func uniqueLines(of parts: [String]) -> [String] {
        var kept = [String]()
        var seenLines = Set<String>()
        var words = [String]()
        var positions = [String: [Int]]()

        func appendNormal(_ normal: String) {
            guard !normal.isEmpty else { return }
            seenLines.insert(normal)
            for token in normal.split(separator: " ") {
                let word = String(token)
                positions[word, default: []].append(words.count)
                words.append(word)
            }
        }

        func known(_ normal: String) -> Bool {
            if normal.isEmpty || seenLines.contains(normal) { return true }
            let needle = normal.split(separator: " ").map(String.init)
            guard !needle.isEmpty else { return true }
            var rarest = 0
            var fewest = Int.max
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

        for part in parts {
            let lines = readableLines(part)
            guard !lines.isEmpty else { continue }
            let normals = lines.map(comparable)
            let long = normals.map { $0.count >= 12 }
            let knownCount = normals.indices.filter { known(normals[$0]) }.count
            let twin = !kept.isEmpty && Double(knownCount) >= Double(lines.count) * 0.8
            var index = 0
            while index < lines.count {
                if long[index] {
                    if !known(normals[index]) {
                        kept.append(lines[index])
                        appendNormal(normals[index])
                    }
                    index += 1
                    continue
                }
                // A run of short lines, judged together.
                var end = index
                while end < lines.count, !long[end] { end += 1 }
                let run = index..<end
                let before = index > 0 ? known(normals[index - 1]) : twin
                let after = end < lines.count ? known(normals[end]) : twin
                let drop = run.allSatisfy { known(normals[$0]) } && before && after && (twin || (index > 0 && end < lines.count))
                if !drop {
                    for line in run {
                        kept.append(lines[line])
                        appendNormal(normals[line])
                    }
                }
                index = end
            }
        }
        return kept
    }

    // MARK: - Routing

    static func evidence(in message: BillingMessage, date: Date, messageID: String) async throws -> [MailEvidence] {
        try Task.checkCancellation()
        let channel = MerchantResolver.channel(forSender: message.sender)
        switch channel {
        case .payPal:
            // Statements, marketing and money received are noise. Only the parser decides.
            count(.parser)
            return PayPalReceipt.parse(message, date: date).map { [evidence(from: $0, message: message, messageID: messageID)] } ?? []
        case .googlePlay:
            if let receipt = PlayReceipt.parse(message, date: date) {
                count(.parser)
                return [evidence(from: receipt, message: message, messageID: messageID)]
            }
            // PlayReceipt currently parses EN/IT deterministically; fall back to general extraction for
            // billing-worded Google Play mail in other supported languages (FR/DE/ES/NL/PT).
            if !PlayReceipt.isExcludedSubject(message.subject), MailTriage.hasBillingWording(message.subject) {
                let document = Document(message, date: date, messageID: messageID, channel: channel)
                if !["en", "it", "und"].contains(document.language) {
                    return try await extract(document).evidence
                }
            }
            count(.parser)
            return []
        case .appStore:
            // nil: not recognised, the general reader takes over. Empty: recognised with nothing to record.
            if let receipts = AppleReceipt.parse(message, date: date) {
                count(.parser)
                return receipts.map { evidence(from: $0, message: message, messageID: messageID) }
            }
            if AppleReceipt.isExcludedSubject(message.subject) {
                count(.parser)
                return []
            }
            let document = Document(message, date: date, messageID: messageID, channel: channel)
            return try await extract(document).evidence
        default:
            if let receipt = ProcessorReceipt.parse(message, date: date) {
                count(.parser)
                return [evidence(from: receipt, channel: channel, message: message, messageID: messageID)]
            }
            let document = Document(message, date: date, messageID: messageID, channel: channel)
            return try await extract(document).evidence
        }
    }

    /// How one message was handled, counted for the scan report.
    enum Route: String, Sendable, CaseIterable {
        /// The PayPal or Google Play parser.
        case parser
        /// No amount and no subscription or lifecycle wording: `.other` without the model.
        case noModelOther
        /// A plain receipt or a promotion with no subscription or lifecycle wording, read without the model.
        case noModelReceipt
        /// The model's answer on the first slice of the message.
        case model
        /// The model's answer on a shorter slice after the first overflowed the context.
        case modelRetry
        /// The model was unavailable, refused or failed: the deterministic fallback.
        case fallbackAfterRefusal
    }

    /// Counters since launch or the last `resetStats()`: messages per route and the cost of model calls.
    struct Stats: Sendable, Equatable {
        var routes: [Route: Int] = [:]
        /// Model calls made, including a retry on a shorter slice.
        var modelCalls = 0
        var modelSeconds = 0.0
        var inputTokens = 0
        var cachedInputTokens = 0
        var outputTokens = 0
    }

    static let statsStore = Mutex(Stats())
    static var stats: Stats { statsStore.withLock { $0 } }
    static func resetStats() { statsStore.withLock { $0 = Stats() } }
    static func count(_ route: Route) { statsStore.withLock { $0.routes[route, default: 0] += 1 } }

    /// The routed read of a message that is neither PayPal nor Google Play: the gate first, the model only
    /// when the text can be about a subscription.
    static func extract(_ document: Document) async throws -> (evidence: [MailEvidence], route: Route) {
        switch gate(document) {
        case .other(let found):
            count(.noModelOther)
            return (found, .noModelOther)
        case .receipt(let found):
            count(.noModelReceipt)
            return (found, .noModelReceipt)
        case .model:
            let answer = try await modelAnswer(for: document)
            let route: Route = answer.map { $0.retried ? .modelRetry : .model } ?? .fallbackAfterRefusal
            count(route)
            return (evidence(for: document, proposed: answer?.events), route)
        }
    }

    /// The deterministic half: a verified proposal, or the fallback when nothing usable was proposed.
    static func evidence(for document: Document, proposed: [RawEvent]?) -> [MailEvidence] {
        let verified = proposed.map { verify($0, in: document) } ?? []
        return verified.isEmpty ? fallback(for: document) : verified
    }

    // MARK: - Gate

    enum GateDecision: Sendable {
        case other([MailEvidence])
        case receipt([MailEvidence])
        case model
    }

    /// Subscription, renewal, cancellation, trial, membership, plan, expiry, failure, refund, price, mandate,
    /// due-bill and insurance wording, folded, in the seven supported languages.
    static let lifecycleWording = #"\b(?:subscri\w*|abonn\w*|abbonam\w*|abbonat\w*|suscri\w*|assin\w*|lidmaatschap\w*|lid worden|mitglied\w*|member\w*|tessera|socio|soci[oa]s|adhesion|iscrizion\w*|iscritt\w*|renew\w*|rinnov\w*|renouvel\w*|verlanger\w*|renova\w*|verleng\w*|cancel\w*|annul\w*|disdett\w*|disdic\w*|disdir\w*|resili\w*|kundig\w*|storn\w*|opzeg\w*|opgezegd|trial|prova gratuita|periodo di prova|essai\w*|probe\w*|prueba\w*|proef\w*|teste gratis|periodo de teste|plan|plans|piano|piani|forfait|tarif\w*|abo|abos|contract\w*|contratt\w*|contrat\w*|vertrag\w*|contrato\w*|expir\w*|scad\w*|abgelaufen|ablauf\w*|caduc\w*|vence\w*|vencim\w*|verlop\w*|verval\w*|(?:payment|charge|billing|card|debit|renewal|transaction|transfer|autopay)\w* fail\w*|fail\w* (?:payment|charge|billing|debit|renewal|transaction|to (?:charge|collect|process|bill|debit))|declined|unsuccessful|non (?:e )?(?:stat[oa] )?riusc\w*|non (?:e )?andat[oa] a buon fine|rifiutat\w*|echou\w*|echec|refuse\w*|fehlgeschlagen|abgelehnt|rechazad\w*|fallid\w*|mislukt|geweigerd|recusad\w*|nao conseguimos|refund\w*|rimbors\w*|rembours\w*|erstatt\w*|gutschrift|reembols\w*|devoluci\w*|terugbetal\w*|estorn\w*|price change|new price|nuovo prezzo|nouveau (?:prix|tarif)|neuer preis|preis\w*anpassung|preiserhohung|nuevo precio|nieuwe prijs|prijswijziging|novo preco|reajuste|welcome|benvenut\w*|bienvenue|willkommen|bienvenid\w*|welkom|bem-vind\w*|mandat\w*|direct debit|sepa|lastschrift\w*|domicilia\w*|incasso|debito direto|prelevement\w*|addebito diretto|recurring|ricorrent\w*|recurrent\w*|wiederkehrend\w*|terugkerend\w*|recorrente|auto-?renew\w*|automatic(?:ally)? (?:renew\w*|charg\w*|debit\w*|bill\w*|pay\w*|deduct\w*)|rinnov\w* automatic\w*|addebit\w* automatic\w*|prelevement\w* automatique\w*|renouvellement\w* automatique\w*|automatisch\w* (?:verlanger\w*|abbuch\w*|abgebucht|einzug|eingezogen|verleng\w*|afgeschreven|incasso)|renovaci\w* automatic\w*|cargo automatic\w*|renovacao automatica|cobranca automatica|debito automatico|(?:payment|balance|total|bill|invoice|amount|premium|renewal) due|is due|due (?:date|on|by)|scadenza|da pagare|a payer|echeance|fallig\w*|zu zahlen|zahlbar|a pagar|te betalen|valor a pagar|(?:your |monthly |new |latest |current |utility |electricity |gas |water |phone |internet |energy )bills?|bill (?:is |has |for |due|ready|available|statement|period|summary|amount|total)|bolletta|bollette|abschlag\w*|canone|quota|cuota\w*|mensualite\w*|mensalidade|premium|premio|prime|polizz\w*|(?:insurance |health |car |home |life |travel |auto |your |new |active |motor |pet |rental )polic(?:y|ies)|polic(?:y|ies) (?:number|no|#|holder|renewal|schedule|document|premium|period|start|end|expir)|poliza\w*|police d'assurance|apolice|versicherung\w*|seguro|verzekering\w*|insurance|assicuraz\w*|assurance)\b"#

    /// Payment failure, mandate, or price-change wording that matters even in an unpriced message.
    static let unpricedCriticalWording = #"\b(?:(?:payment|charge|billing|card|debit|renewal|transaction|transfer|autopay)\w* fail\w*|fail\w* (?:payment|charge|billing|debit|renewal|transaction|to (?:charge|collect|process|bill|debit))|declined|unsuccessful|non (?:e )?(?:stat[oa] )?riusc\w*|non (?:e )?andat[oa] a buon fine|rifiutat\w*|echou\w*|echec|refuse\w*|fehlgeschlagen|abgelehnt|rechazad\w*|fallid\w*|mislukt|geweigerd|recusad\w*|nao conseguimos|price change|new price|nuovo prezzo|nouveau (?:prix|tarif)|neuer preis|preis\w*anpassung|preiserhohung|nuevo precio|nieuwe prijs|prijswijziging|novo preco|reajuste|mandat\w*|direct debit|sepa|lastschrift\w*|domicilia\w*|incasso|debito direto|prelevement\w*|addebito diretto)\b"#

    /// Mails whose reading does not depend on the model: money paid to the reader, editorial content,
    /// and an invoice notice that states its due date in the subject and its amount only in an attachment.
    static func deterministicNotice(_ document: Document) -> GateDecision? {
        let identity = MerchantResolver.identity(named: document.channel == .direct ? nil : businessNamed(in: document), sender: document.sender)
        func make(_ kind: MailEvidence.Kind, cycle: BillingCycle? = nil, next: Date? = nil) -> [MailEvidence] {
            [MailEvidence(messageID: document.messageID, date: document.date, channel: document.channel, merchant: identity,
                          kind: kind, statedCycle: cycle, nextChargeDate: next,
                          subscriptionReference: kind == .other ? nil : contractReference(in: document.lines),
                          excerpt: excerpt([document.subject]), subject: document.subject, sender: document.sender)]
        }
        if paysTheReader(document) { return .other(make(.other)) }
        if isPromotion(document) { return .other(make(.other)) }
        if isEditorial(document) { return .other(make(.other)) }
        if requestsNonPaymentAction(document) { return .other(make(.other)) }
        if isPenaltyOrFine(document) { return .other(make(.other)) }
        if isGeneralTermsOrFeeNotice(document.subject), !statesPaid(document.subject + "\n" + document.text),
           !issuesBill(document), !statesSettled(document), !statesCompletedOwnPayment(document) {
            return .other(make(.other))
        }
        if let due = invoiceDueDate(document), document.allOccurrences.allSatisfy({ !$0.money.hasMarker }) {
            let cues = cycleCues(in: billingText(document))
            return .receipt(make(.upcomingCharge, cycle: cues.count == 1 ? cues.first : nil, next: due))
        }
        return nil
    }

    /// Decides before the model whether the text can be about a subscription at all.
    /// No amount and no lifecycle wording: `.other`. An amount but no lifecycle or period wording: the
    /// deterministic reading, when it names the merchant and reads a single labelled total or the message is
    /// a promotion. Everything else, and every receipt the deterministic reading cannot settle, goes to the model.
    static func gate(_ document: Document) -> GateDecision {
        // What the message says about the reader: the subject, the opening, the billing block and the lines
        // just after it. Trailing legal prose ("your right to a refund", "cancellation policy") says nothing.
        let money = Set(document.allOccurrences.map(\.line))
        let end = max(10, (money.max() ?? 0) + 3)
        let statements = [document.foldedSubject] + document.lines.prefix(end).enumerated().compactMap { index, line in
            document.footerIndices.contains(index) || (line.count > 200 && !money.contains(index)) ? nil : document.foldedLines[index]
        }
        let text = statements.joined(separator: "\n")
        if let decided = deterministicNotice(document) { return decided }
        // Structured subscription receipts (Stripe, SaaS) that print a single clean Amount Paid +
        // named plan (including clean prorated upgrade receipts) don't need an on-device LLM call.
        if let structured = structuredSubscriptionReceipt(document) { return .receipt(structured) }
        let hasPricedAmount = document.allOccurrences.contains { $0.money.hasMarker }
        // One-off travel/event tickets and shipping dispatches without subscription wording settle at the gate
        // whenever they are unpriced or fallback reads a single unambiguous total.
        if (isTravelOrEvent(document) || isShippingNotice(document)), !statesSubscription(document),
           subjectStatus(document.subject) == nil {
            let found = fallback(for: document)
            if found.count == 1, let only = found.first, MerchantResolver.isNamed(only.merchant),
               !hasPricedAmount || only.amount != nil {
                return only.kind == .other ? .other(found) : .receipt(found)
            }
        }
        // Unambiguous subject-stated refunds (unpriced or with a single labelled total) and unpriced expiry
        // notices settle via fallback without invoking the LLM.
        if let status = subjectStatus(document.subject), status == .refund || (status == .ended && !renewalComesDue(document)) {
            let found = fallback(for: document)
            if found.count == 1, let only = found.first, only.kind == status, MerchantResolver.isNamed(only.merchant),
               (status == .ended && !hasPricedAmount) || (status == .refund && (!hasPricedAmount || only.amount != nil)) {
                return .receipt(found)
            }
        }
        if issuesBill(document) || statesSettledPurchase(document) || statesIssuedPolicy(document) || enrolsContract(document) || statesSignedContract(document) { return .model }
        let priced = hasPricedAmount ||
            document.lines.contains { line in rangedMoney(in: line, allowBare: false, keepUnits: true).contains { $0.money.hasMarker } }
        let unsigned = statesPaid(document.subject + "\n" + document.text) && document.allOccurrences.contains { $0.money.hasDecimals }
        // Unpriced notices with no subscription wording, no cycle, no status cue, and no payment failure /
        // mandate / price-change wording settle as `.other` without invoking the LLM (avoiding stray words
        // like "welcome", "plan", "member", or "expires" in newsletters and account notifications).
        if !priced, !unsigned, !statesSettled(document), !renewalComesDue(document),
           !announcesReadySubscription(document.subject), !statesDuePayment(text), !statesCompletedOwnPayment(document),
           subjectStatus(document.subject) == nil,
           ![.started, .upcomingCharge, .priceChange, .authorization, .paymentFailed].contains(subjectKind(document.subject)),
           !statesSubscription(document), cycleCues(in: text).isEmpty, servicePeriodCues(in: document).isEmpty,
           !text.matchesRegex(unpricedCriticalWording) {
            let found = fallback(for: document)
            if found.count == 1, found[0].kind == .other { return .other(found) }
        }
        if text.matchesRegex(lifecycleWording) { return .model }
        if !cycleCues(in: text).isEmpty || !servicePeriodCues(in: document).isEmpty || statesDuePayment(text) { return .model }
        let found = fallback(for: document)
        guard found.count == 1, let only = found.first else { return .model }
        let named = MerchantResolver.isNamed(only.merchant)
        // An amountless completed payment is settled here; one with an unsigned amount is the model's to read.
        if !priced, !unsigned, named, only.kind == .charge, only.amount == nil, statesCompletedOwnPayment(document) { return .receipt(found) }
        if !priced { return only.kind == .other && !unsigned ? .other(found) : .model }
        if only.kind == .charge, only.amount != nil, named { return .receipt(found) }
        let invitations = document.invitationIndices
        if only.kind == .other, named, isOfferOnly(document, invitations: invitations) { return .receipt(found) }
        return .model
    }

    /// Reads a structured subscription receipt (e.g., Stripe "Max plan" + "Amount paid")
    /// without invoking the LLM. Ambiguous, conflicting or status-change mail still goes to the model.
    static func structuredSubscriptionReceipt(_ document: Document) -> [MailEvidence]? {
        guard subjectStatus(document.subject) == nil,
              subjectKind(document.subject) != .priceChange,
              !announcesStart(document.subject),
              !announcesFutureStart(document.subject) else { return nil }
        let combined = document.subject + "\n" + document.text
        guard !statesDuePayment(combined), !warnsOfExpiry(combined) else { return nil }
        guard let facts = document.sections.lazy.compactMap({
            MailReceiptFacts.extract(in: $0, subject: document.subject, sender: document.sender, date: document.date)
        }).first, facts.isSubscriptionReceipt, facts.amountPaid > 0 else { return nil }
        let merchant: String?
        if document.channel == .direct {
            merchant = document.sender.isEmpty ? printedMerchant(in: document) : nil
        } else {
            merchant = businessNamed(in: document)
        }
        let identity = MerchantResolver.identity(named: merchant, sender: document.sender)
        guard MerchantResolver.isNamed(identity) else { return nil }
        let currency = resolveCurrency(facts.currency, stated: nil, document: document, occurrences: document.allOccurrences)
        guard let currency else { return nil }
        let cues = cycleCues(in: billingText(document)).union(servicePeriodCues(in: document))
        if cues.count > 1 { return nil }
        let cycle = facts.cycle ?? cues.first ?? cycleFromRenewalDate(in: document)
        let product = productName(facts.name)
        return [MailEvidence(messageID: document.messageID, date: document.date, channel: document.channel, merchant: identity,
                             product: product, kind: .charge, amount: facts.amountPaid, currency: currency,
                             statedCycle: cycle, reference: labeledReference(in: document.lines),
                             subscriptionReference: contractReference(in: document.lines),
                             excerpt: excerpt([facts.excerpt]), subject: document.subject, sender: document.sender)]
    }

    /// Fast deterministic extraction for completion-pass siblings of an already-settled series.
    /// Uses the series template (known merchant, kind, and optional cycle) to read the sibling's
    /// amount, currency, due date and references without invoking the LLM; falls back to full
    /// extraction (including the LLM) whenever the message signals a different status or its
    /// amount/facts are ambiguous.
    static func evidenceForSeriesSibling(in message: BillingMessage, date: Date, messageID: String,
                                         template: MailEvidence) async throws -> [MailEvidence] {
        try Task.checkCancellation()
        let channel = MerchantResolver.channel(forSender: message.sender)
        if channel == .payPal || channel == .googlePlay || channel == .appStore {
            return try await evidence(in: message, date: date, messageID: messageID)
        }
        if let receipt = ProcessorReceipt.parse(message, date: date) {
            count(.parser)
            return [evidence(from: receipt, channel: channel, message: message, messageID: messageID)]
        }
        let document = Document(message, date: date, messageID: messageID, channel: channel)
        // A payment processor (Stripe, Paddle, etc.) sends receipts for many unrelated merchants:
        // only trust the sibling template when this message actually prints the template's merchant.
        if channel == .processor {
            let needle = fold(template.merchant.name)
            let matchesMerchant = needle.count >= 2 && (document.foldedSubject.contains(needle) ||
                document.foldedLines.indices.contains { !document.footerIndices.contains($0) && document.foldedLines[$0].contains(needle) })
            guard matchesMerchant else { return try await extract(document).evidence }
        }
        if let decided = deterministicNotice(document) {
            switch decided {
            case .other(let found):
                count(.noModelOther)
                return found
            case .receipt(let found):
                count(.noModelReceipt)
                return found
            case .model:
                break
            }
        }
        // Any status change, failure, or non-payment action must take the full extraction path.
        if subjectStatus(document.subject) != nil || subjectKind(document.subject) == .priceChange ||
            announcesStart(document.subject) || requestsNonPaymentAction(document) ||
            document.lines.contains(where: { !isFooter($0) && statesFailedCharge($0) }) {
            return try await extract(document).evidence
        }
        if let structured = structuredSubscriptionReceipt(document) {
            count(.noModelReceipt)
            return structured
        }
        let invitations = document.invitationIndices
        let renewalDue = renewalComesDue(document)
        let offerLines = renewalDue ? Set<Int>() : invitations
        let all = document.allOccurrences
        let offerValues = Set(all.filter { offerLines.contains($0.line) }.map(\.money.value))
        let kept = all.filter { occ in
            !offerLines.contains(occ.line) && !document.footerIndices.contains(occ.line) &&
                !(isInstalment(document.lines[occ.line]) && !statesPaid(document.lines[occ.line])) &&
                !(offerValues.contains(occ.money.value) && !isTotalLine(occ.label))
        }
        let totals = kept.filter { $0.money.hasMarker && $0.money.value > 0 && isTotalLine($0.label) && !isSecondaryLine($0.label) }
        let unambiguousTotal = Set(totals.map(\.money.value)).count == 1
        var chosen: Occurrence?
        if unambiguousTotal {
            chosen = totals.first
        } else if let templateAmount = template.amount, templateAmount > 0,
                  let matchedTotal = totals.first(where: {
                      $0.money.value == templateAmount &&
                          (template.currency == nil || compatible($0.money.currency, template.currency))
                  }) {
            chosen = matchedTotal
        } else if renewalDue, let term = renewalTerm(all: all, kept: kept, document: document) {
            chosen = term.price
        } else {
            let priced = kept.filter { $0.money.hasMarker && $0.money.value > 0 && !isSecondaryLine($0.label) }
            if Set(priced.map(\.money.value)).count == 1 {
                chosen = priced.first
            } else if let templateAmount = template.amount, templateAmount > 0,
                      let matchedPriced = priced.first(where: {
                          $0.money.value == templateAmount &&
                              (template.currency == nil || compatible($0.money.currency, template.currency))
                      }) {
                chosen = matchedPriced
            } else if let premium = attachmentPremium(document, excluding: offerValues) {
                chosen = premium
            }
        }
        let combined = document.subject + "\n" + document.text
        var kind = template.kind
        if kind == .charge, renewalDue || (statesDuePayment(combined) && !statesSettled(document)) || (issuesBill(document) && !statesPaid(combined)) {
            kind = .upcomingCharge
        }
        let future = ((renewalDue ? statedExpiry(in: document) : nil) ?? statedChargeDate(in: document) ??
                      (kind == .upcomingCharge ? statedFutureDebit(in: document) ?? statedDueDate(in: document) ?? invoiceDueDate(document) : nil))
            .flatMap { plausible($0, after: document.date, from: -3, to: 800) ? $0 : nil }
        let cues = cycleCues(in: billingText(document)).union(servicePeriodCues(in: document))
        let cycle = (cues.count == 1 ? cues.first : nil) ?? template.statedCycle
        if let chosen {
            let currency = resolveCurrency(chosen.money.currency, stated: nil, document: document, occurrences: kept)
            guard let currency else { return try await extract(document).evidence }
            // Currency mismatch or sharp charge-amount divergence signals a different product, tier,
            // or one-time top-up sharing the same receipt template: let full extraction read it.
            if let templateCurrency = template.currency, currency != templateCurrency {
                return try await extract(document).evidence
            }
            if (kind == .charge || kind == .upcomingCharge), let templateAmount = template.amount, templateAmount > 0 {
                let ratio = NSDecimalNumber(decimal: chosen.money.value / templateAmount).doubleValue
                // Direct recurring utility/usage bills with a single unambiguous labelled total can
                // legitimately fluctuate seasonally (e.g. winter vs summer energy); keep the tighter
                // 0.5x–2.0x guard for processors or non-total fallback amounts.
                let bounds: ClosedRange<Double> = (channel == .direct && unambiguousTotal) ? 0.15...6.0 : 0.5...2.0
                if !bounds.contains(ratio) {
                    return try await extract(document).evidence
                }
            }
            let identity = template.channel == .direct
                ? MerchantResolver.identity(named: template.merchant.name, sender: document.sender)
                : template.merchant
            let siblingProduct: String? = template.product.flatMap { name in
                let needle = fold(name)
                return (!needle.isEmpty && (document.foldedSubject.contains(needle) || document.foldedLines.contains { $0.contains(needle) })) ? name : nil
            }
            count(.noModelReceipt)
            return [MailEvidence(messageID: document.messageID, date: document.date, channel: document.channel,
                                 merchant: identity, product: siblingProduct, kind: kind,
                                 amount: chosen.money.value, currency: currency, statedCycle: cycle,
                                 nextChargeDate: future,
                                 reference: eventKinds.contains(kind) ? labeledReference(in: document.lines) : nil,
                                 subscriptionReference: contractReference(in: document.lines),
                                 excerpt: proof(for: Money(value: chosen.money.value, currency: currency),
                                                product: siblingProduct, merchant: identity.name,
                                                document: document, occurrences: kept),
                                 subject: document.subject, sender: document.sender)]
        }
        // Unpriced series (e.g. renewal reminders or "invoice available" notices that never state an
        // amount) can also settle without the LLM when this sibling has no amounts at all.
        if template.amount == nil, kept.allSatisfy({ !$0.money.hasMarker }) {
            let identity = template.channel == .direct
                ? MerchantResolver.identity(named: template.merchant.name, sender: document.sender)
                : template.merchant
            let siblingProduct: String? = template.product.flatMap { name in
                let needle = fold(name)
                return (!needle.isEmpty && (document.foldedSubject.contains(needle) || document.foldedLines.contains { $0.contains(needle) })) ? name : nil
            }
            count(.noModelReceipt)
            return [MailEvidence(messageID: document.messageID, date: document.date, channel: document.channel,
                                 merchant: identity, product: siblingProduct, kind: kind,
                                 statedCycle: cycle, nextChargeDate: future,
                                 subscriptionReference: contractReference(in: document.lines),
                                 excerpt: excerpt([document.subject]), subject: document.subject, sender: document.sender)]
        }
        return try await extract(document).evidence
    }

    /// Fast extraction for a `.oneOff` cluster (a single email from a direct sender that wrote
    /// nothing else in the scan window). `SubscriptionLedger` can only turn a one-email direct
    /// sender into a candidate if the email carries recurring/subscription/contract/future-charge
    /// terms (and past 13 months, only yearly/multi-year terms, contracts, or a future date).
    /// Emails without those signals settle deterministically without invoking the LLM.
    static func evidenceForOneOff(in message: BillingMessage, date: Date, messageID: String,
                                  asOf: Date) async throws -> [MailEvidence] {
        try Task.checkCancellation()
        let channel = MerchantResolver.channel(forSender: message.sender)
        if channel != .direct {
            return try await evidence(in: message, date: date, messageID: messageID)
        }
        if let receipt = ProcessorReceipt.parse(message, date: date) {
            count(.parser)
            return [evidence(from: receipt, channel: channel, message: message, messageID: messageID)]
        }
        let document = Document(message, date: date, messageID: messageID, channel: channel)
        if let decided = deterministicNotice(document) {
            switch decided {
            case .other(let found):
                count(.noModelOther)
                return found
            case .receipt(let found):
                count(.noModelReceipt)
                return found
            case .model:
                break
            }
        }
        if let structured = structuredSubscriptionReceipt(document) {
            count(.noModelReceipt)
            return structured
        }
        let cues = cycleCues(in: billingText(document)).union(servicePeriodCues(in: document))
        let hasRecurringSignal = statesSubscription(document) || !cues.isEmpty || renewalComesDue(document) ||
            statesIssuedPolicy(document) || enrolsContract(document) || statesSignedContract(document) ||
            announcesReadySubscription(document.subject) || statedChargeDate(in: document) != nil ||
            statedFutureDebit(in: document) != nil ||
            [.started, .upcomingCharge, .priceChange, .authorization].contains(subjectKind(document.subject))
        if !hasRecurringSignal {
            let found = fallback(for: document)
            let isOther = found.allSatisfy { $0.kind == .other }
            count(isOther ? .noModelOther : .noModelReceipt)
            return found
        }
        if asOf.timeIntervalSince(date) > 396 * 86_400 {
            let hasLongTermSignal = cues.contains(.yearly) || cues.contains(.everyTwoYears) ||
                statesIssuedPolicy(document) || enrolsContract(document) || statesSignedContract(document) ||
                (statedChargeDate(in: document).map { $0 > asOf } ?? false) ||
                (statedFutureDebit(in: document).map { $0 > asOf } ?? false) ||
                (statedExpiry(in: document).map { $0 > asOf } ?? false)
            if !hasLongTermSignal {
                let found = fallback(for: document)
                let isOther = found.allSatisfy { $0.kind == .other }
                count(isOther ? .noModelOther : .noModelReceipt)
                return found
            }
        }
        return try await extract(document).evidence
    }

    // MARK: - Intermediary parsers

    static func evidence(from receipt: ProcessorReceipt, channel: MailEvidence.Channel,
                         message: BillingMessage, messageID: String) -> MailEvidence {
        let merchant = MerchantResolver.identity(named: receipt.merchant, sender: message.sender)
        let ends = receipt.kind == .cancelled || receipt.kind == .ended
        return MailEvidence(messageID: messageID, date: receipt.date, channel: channel, merchant: merchant,
                            product: receipt.product, kind: receipt.kind, amount: receipt.amount,
                            currency: receipt.currency?.uppercased(), statedCycle: receipt.cycle,
                            nextChargeDate: ends ? nil : receipt.nextChargeDate,
                            accessEnds: receipt.accessEnds, reference: receipt.reference,
                            paymentMethod: receipt.paymentMethod,
                            excerpt: excerpt([receipt.excerpt]), subject: message.subject, sender: message.sender)
    }

    static func evidence(from receipt: AppleReceipt, message: BillingMessage, messageID: String) -> MailEvidence {
        let kind: MailEvidence.Kind = switch receipt.kind {
        case .payment: .charge
        case .renewalReminder: .upcomingCharge
        case .started: .started
        case .cancelled: .cancelled
        case .billingProblem: .paymentFailed
        }
        let merchant = MerchantResolver.identity(named: receipt.merchant, sender: message.sender)
        return MailEvidence(messageID: messageID, date: receipt.date, channel: .appStore, merchant: merchant,
                            product: receipt.plan, kind: kind, amount: receipt.amount, currency: receipt.currency,
                            statedCycle: receipt.cycle, nextChargeDate: receipt.renewalDate,
                            accessEnds: receipt.accessEndDate, reference: receipt.orderID,
                            excerpt: receipt.excerpt, subject: message.subject, sender: message.sender)
    }

    static func evidence(from receipt: PayPalReceipt, message: BillingMessage, messageID: String) -> MailEvidence {
        let kind: MailEvidence.Kind = switch receipt.kind {
        case .payment: .charge
        case .authorization: .authorization
        case .cancelled: .cancelled
        }
        return MailEvidence(messageID: messageID, date: receipt.date, channel: .payPal,
                            merchant: MerchantResolver.identity(named: receipt.merchant, sender: message.sender),
                            kind: kind, amount: receipt.amount, currency: receipt.currency?.uppercased(),
                            statedCycle: receipt.cycle, reference: receipt.transactionID,
                            subscriptionReference: receipt.agreementID,
                            excerpt: excerpt([receipt.excerpt]), subject: message.subject, sender: message.sender)
    }

    static func evidence(from receipt: PlayReceipt, message: BillingMessage, messageID: String) -> MailEvidence {
        let kind: MailEvidence.Kind = switch receipt.kind {
        case .payment: .charge
        case .renewalReminder: .upcomingCharge
        case .cancelled: .cancelled
        case .expired: .ended
        case .billingProblem: .paymentFailed
        // A paused plan is the user's choice. Anything else on hold is a payment problem.
        case .suspended: receipt.excerpt.regexRange(#"(?i)\bpaus|\bin pausa\b"#) != nil ? .ended : .paymentFailed
        case .reactivated: .started
        case .introPriceEnding: .priceChange
        }
        // Play names plans as "200 GB (Google One)": the app is the merchant, the tier the product.
        var merchant: String? = receipt.plan.isEmpty ? nil : receipt.plan
        var product: String? = nil
        if let match = firstMatch(#"^(.+?)\s*\(([^()]{2,80})\)$"#, in: receipt.plan) {
            merchant = match[2]
            product = match[1]
        }
        let ends = kind == .cancelled || kind == .ended
        return MailEvidence(messageID: messageID, date: receipt.date, channel: .googlePlay,
                            merchant: MerchantResolver.identity(named: merchant, sender: message.sender),
                            product: product, kind: kind, amount: receipt.amount, currency: receipt.currency?.uppercased(),
                            statedCycle: receipt.cycle,
                            nextChargeDate: ends ? nil : receipt.renewalDate ?? receipt.introEndDate,
                            accessEnds: receipt.accessEndDate,
                            reference: receipt.orderID, subscriptionReference: receipt.orderBase,
                            paymentMethod: receipt.paymentMethod,
                            excerpt: excerpt([receipt.excerpt]), subject: message.subject, sender: message.sender)
    }

}
