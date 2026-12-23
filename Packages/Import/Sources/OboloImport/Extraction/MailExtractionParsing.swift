import Foundation
import OboloCore

extension MailExtraction {
    // MARK: - Fallback

    /// What can be established without the model: a labelled receipt, subject cues, or at
    /// least the contact itself so the ledger sees the merchant wrote.
    static func fallback(for document: Document) -> [MailEvidence] {
        let identity = MerchantResolver.identity(named: document.channel == .direct ? nil : businessNamed(in: document),
                                                 sender: document.sender)
        func make(_ kind: MailEvidence.Kind, product: String? = nil, money: Money? = nil, cycle: BillingCycle? = nil,
                  proof: [String] = []) -> [MailEvidence] {
            [MailEvidence(messageID: document.messageID, date: document.date, channel: document.channel, merchant: identity,
                          product: product, kind: kind, amount: money?.value, currency: money?.currency, statedCycle: cycle,
                          reference: eventKinds.contains(kind) ? labeledReference(in: document.lines) : nil,
                          subscriptionReference: contractReference(in: document.lines),
                          excerpt: excerpt(proof.isEmpty ? [document.subject] : proof),
                          subject: document.subject, sender: document.sender)]
        }
        if let facts = document.sections.lazy.compactMap({
            MailReceiptFacts.extract(in: $0, subject: document.subject, sender: document.sender, date: document.date)
        }).first, facts.isSubscriptionReceipt {
            return make(.charge, product: facts.name, money: Money(value: facts.amountPaid, currency: facts.currency),
                        cycle: facts.cycle, proof: [facts.excerpt])
        }
        let subject = fold(document.subject)
        var kind = cueKinds.first { subject.regexRange($0.pattern) != nil }?.kind
        if announcesReadySubscription(document.subject) { kind = .started }
        // The reader's subscription expires ahead: its renewal comes due on that date.
        if [nil, .other, .ended, .upcomingCharge, .charge].contains(kind), renewalComesDue(document) {
            var due = make(.upcomingCharge)
            due[0].nextChargeDate = statedExpiry(in: document)
            return due
        }
        let invitations = document.invitationIndices
        if [.charge, .upcomingCharge, .started].contains(kind), isOfferOnly(document, invitations: invitations) { kind = .other }
        if kind == .started, !statesSubscription(document), !announcesReadySubscription(document.subject) {
            kind = statesPaid(document.text) ? .charge : .other
        }
        if kind == .paymentFailed, !failedPaymentIsRecurring(document) { kind = .other }
        if kind == .priceChange, !concernsOwnService(document) || isGeneralTermsOrFeeNotice(document.subject) { kind = .other }
        if [.charge, .upcomingCharge].contains(kind), isPenaltyOrFine(document) { kind = .other }
        if [.cancelled, .ended, .started].contains(kind), !statesOwnLifecycle(document) { kind = .other }
        if [.cancelled, .ended, .paymentFailed].contains(kind), concernsOrderOrPayment(document) { kind = .other }
        if [nil, .other].contains(kind), statesCompletedOwnPayment(document) { kind = .charge }
        if kind == .charge, statedFutureDebit(in: document) != nil, !statesSettled(document) { kind = .upcomingCharge }
        if [.charge, .upcomingCharge, .priceChange, .started].contains(kind), requestsNonPaymentAction(document) { kind = .other }
        if isPromotion(document) { kind = .other }
        else if [nil, .other, .charge].contains(kind), issuesBill(document), !statesPaid(document.text) { kind = .upcomingCharge }
        else if [nil, .other, .upcomingCharge].contains(kind), statesSettled(document) {
            var settled = make(.charge)
            if let premium = attachmentPremium(document, excluding: Set(document.allOccurrences.filter { invitations.contains($0.line) }.map(\.money.value))) {
                settled[0].amount = premium.money.value
                settled[0].currency = resolveCurrency(premium.money.currency, stated: nil, document: document, occurrences: document.allOccurrences)
                let cues = cycleCues(in: billingText(document)).union(servicePeriodCues(in: document))
                settled[0].statedCycle = cues.count == 1 ? cues.first : nil
            }
            return settled
        } else if [nil, .other].contains(kind), enrolsContract(document) || statesSignedContract(document) {
            var started = make(.started)
            if let premium = attachmentPremium(document, excluding: []) {
                started[0].amount = premium.money.value
                started[0].currency = resolveCurrency(premium.money.currency, stated: nil, document: document, occurrences: document.allOccurrences)
                let cues = cycleCues(in: billingText(document)).union(servicePeriodCues(in: document))
                started[0].statedCycle = cues.count == 1 ? cues.first : nil
            }
            return started
        }
        let booking = isBooking(document) && !statesSubscription(document)
        if booking, kind == .upcomingCharge { kind = statesPaid(document.text) ? .charge : .other }
        let occurrences = document.allOccurrences.filter { !invitations.contains($0.line) }
        let totals = occurrences.filter {
            $0.money.hasMarker && isTotalLine($0.label) && !isSecondaryLine($0.label)
        }
        let money = Set(totals.map { $0.money.value }).count == 1 ? totals.first.map { occurrence -> Money in
            var value = occurrence.money
            value.currency = resolveCurrency(value.currency, stated: nil, document: document, occurrences: occurrences)
            return value
        } : nil
        let proof = [document.subject] + (totals.first.map { [document.lines[$0.line]] } ?? [])
        let cues = booking ? [] : cycleCues(in: billingText(document))
        switch kind {
        case nil, .other?:
            return make(.other)
        case .charge?:
            // "Votre paiement a bien été effectué !" with no amount: the payment, dated at the mail.
            guard let money else { return statesCompletedOwnPayment(document) ? make(.charge, proof: [document.subject]) : make(.other) }
            return make(.charge, money: money, cycle: cues.count == 1 ? cues.first : nil, proof: proof)
        case let kind? where kind == .upcomingCharge || kind == .refund || kind == .paymentFailed:
            return make(kind, money: money, proof: proof)
        case let kind?:
            return make(kind)
        }
    }

    static let receiptCue = #"\b(?:receipt|invoice|payment|order|ricevut|fattur|pagament|ordine|recu|factur|paiement|commande|quittung|rechnung|zahlung|bestellung|beleg|recibo|factura|pago|pedido|ontvangst|factuur|betaling|bestelling|fatura|encomenda)"#

    /// Subject cues per kind, all languages folded to lowercase ASCII. First match wins.
    static let cueKinds: [(kind: MailEvidence.Kind, pattern: String)] = [
        (.refund, #"\b(?:refund|rimbors|rembours|erstatt|ruckzahl|gutschrift|reembols|devoluci|terugbetal|restitui|devolu|estorno)"#),
        (.paymentFailed, #"\b(?:payment (?:failed|declined|unsuccessful|problem)|(?:pagamento|addebito) non (?:e )?(?:stato )?(?:andato a buon fine|riuscito)|paiement a echoue|(?:couldn.t|could not|unable to) (?:process|charge)|didn.t go through|pagamento (?:non riuscito|rifiutato|fallito)|problema (?:con il|di) pagamento|echec|paiement (?:refuse|echoue)|fehlgeschlagen|abgelehnt|zahlungsproblem|pago (?:rechazado|fallido)|no (?:hemos podido|pudimos) (?:procesar|cobrar)|betaling (?:mislukt|geweigerd)|nao conseguimos processar|pagamento (?:recusado|falhou))"#),
        (.cancelled, #"\b(?:cancel+(?:ed|ation|led)|annullat|disdett|disdetta|resilie|resiliation|annule|annulation|gekundigt|kundigung|storniert|cancelad|cancelacion|opgezegd|opzegging|geannuleerd|cancelamento)"#),
        (.ended, #"\b(?:expired|has ended|expiring|scadut|scaduto|terminat|expire|abgelaufen|beendet|caducad|expirad|verlopen|beeindigd|expirou)"#),
        (.priceChange, #"\b(?:price (?:change|increase|update)|new price|nuovo prezzo|(?:aumento|variazione|aggiornamento) del prezzo|nouveau (?:prix|tarif)|changement de (?:prix|tarif)|hausse|preisanpassung|preisanderung|preiserhohung|neuer preis|nuevo precio|cambio de precio|subida de precio|prijswijziging|prijsverhoging|nieuwe prijs|termijnbedrag|novo preco|alteracao de preco|reajuste)"#),
        (.upcomingCharge, #"\b(?:renew|reminder|upcoming|payment due|is due|due date|amount due|rinnov|promemoria|scadenza|renouvel|rappel|echeance|verlanger|erinnerung|fallig|abschlag|renovac|renovar|recordatorio|vencimiento|verleng|herinnering|vervaldatum|renovac|lembrete|vencimento)"#),
        (.started, #"\b(?:welcome|trial|benvenut|prova gratuita|bienvenue|essai|willkommen|testzeitraum|probeabo|bienvenid|prueba|welkom|proefperiode|bem-vind|periodo de teste|teste gratis|avaliacao gratuita)"#),
        (.authorization, #"\b(?:mandate|direct debit|billing agreement|mandato|sepa|prelevement automatique|lastschrift|domiciliacion|machtiging|incasso|debito direto)"#),
        (.other, #"\b(?:terms|privacy|policy|newsletter|termini|condizioni|informativa|conditions|confidentialite|agb|datenschutz|nutzungsbedingungen|condiciones|privacidad|voorwaarden|termos|politica de privacidade)"#),
        (.charge, receiptCue)
    ]

    // MARK: - Text

    static func readable(_ text: String) -> String {
        let stripped = text
            .replacingRegex(#"(?is)<(script|style|head)\b[^>]*>.*?</\1\s*>"#, with: "")
            .replacingRegex(#"(?i)</?(?:br|div|p|tr|li|h[1-6]|table)\b[^>]*>"#, with: "\n")
            .replacingRegex(#"(?i)</?[a-z][a-z0-9:-]*(?:\s+[^>]*|\s*/)?\s*>"#, with: " ")
            .replacingRegex(#"(?i)<?\(?(?:https?://|mailto:|www\.)[^\s<>)\]]*\)?>?"#, with: "")
        return MailHTML.decodeEntities(stripped)
            .replacingRegex(#"[\u{200B}-\u{200D}\u{2060}\u{FEFF}\u{034F}\u{00AD}]"#, with: "")
    }

    static func readableLines(_ text: String) -> [String] {
        readable(text).components(separatedBy: .newlines).flatMap { raw -> [String] in
            var tail = raw.replacingRegex(#"[\s\u{00A0}]+"#, with: " ")
                .trimmingCharacters(in: .whitespaces)[...]
            guard tail.contains(where: { $0.isLetter || $0.isNumber }) else { return [] }
            var parts = [String]()
            while tail.count > 300 {
                let prefix = tail.prefix(300)
                let end = prefix.lastIndex { ".!?;".contains($0) }.map { prefix.index(after: $0) } ??
                    prefix.lastIndex(where: \.isWhitespace) ?? prefix.endIndex
                parts.append(String(tail[..<end]).trimmingCharacters(in: .whitespaces))
                tail = tail[end...].drop(while: \.isWhitespace)
            }
            if !tail.isEmpty { parts.append(String(tail)) }
            return parts
        }
    }

    /// Lowercase, without diacritics, letters and digits only.
    static func compact(_ text: String) -> String {
        String(fold(text).unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .replacingOccurrences(of: "ß", with: "ss")
    }

    static func contains(_ haystack: String, _ needle: String) -> Bool {
        let key = compact(needle)
        return key.count >= 2 && haystack.contains(key)
    }

    static func clean(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.init(charactersIn: "\"'“”«»*:-–—"))),
              (1...100).contains(value.count), value.contains(where: \.isLetter),
              !["none", "null", "n/a", "unknown", "nil"].contains(value.lowercased()) else { return nil }
        return value
    }

    static func strippingLegalSuffix(_ name: String) -> String {
        name.replacingRegex(#"(?i)[,.]?\s+(?:inc|ltd|llc|gmbh|ag|srl|s\.r\.l|spa|s\.p\.a|sas|sarl|bv|b\.v|nv|ab|sa|s\.a|plc|co|corp|limited|lda|sl|s\.l)\.?$"#, with: "")
    }

    static func domainLabel(_ domain: String) -> String {
        let parts = domain.split(separator: ".").map(String.init)
        let secondLevel: Set<String> = ["co", "com", "org", "net", "gov", "ac"]
        guard parts.count >= 2 else { return compact(domain) }
        let label = parts.count >= 3 && secondLevel.contains(parts[parts.count - 2]) ? parts[parts.count - 3] : parts[parts.count - 2]
        return compact(label)
    }

    static func excerpt(_ lines: [String]) -> String {
        var seen = Set<String>()
        let unique = lines.map {
            readable($0).replacingRegex(#"\s+"#, with: " ").trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty && seen.insert($0).inserted }
        return String(unique.joined(separator: " … ").prefix(320))
    }

    static func proof(for money: Money?, product: String?, merchant: String?, document: Document,
                              occurrences: [Occurrence]) -> String {
        var picked = [String]()
        if let money, let line = occurrences.first(where: { $0.money.value == money.value })?.line {
            picked.append(document.lines[line])
        }
        if let product, let line = document.lines.first(where: { compact($0).contains(compact(product)) }) {
            picked.append(line)
        }
        if picked.count < 2, let line = document.lines.first(where: { hasClue($0) && !isFooter($0) }) {
            picked.append(line)
        }
        return excerpt(picked.isEmpty ? [document.subject] : Array(picked.prefix(2)))
    }

    /// Kinds that are one billing event, so a transaction, invoice or order number can identify them.
    static let eventKinds: Set<MailEvidence.Kind> = [.charge, .upcomingCharge, .refund, .paymentFailed]

    /// Words for numbers that stay the same across billing events: customer, account, contract,
    /// policy, subscription, membership, mandate. A reference never comes from them.
    static let contractWords = #"(?i)(?:customer|client|account|subscri|member|contract|policy|mandate|abbonam|tessera|utenza|contratt|polizza|codice|cliente|conto|abonn|adh[ée]rent|compte|contrat|police|mandat|kunden|konto|vertrag|mitglied|versicherungs|police|suscrip|socio|cuenta|contrato|p[óo]liza|klant|lidmaat|rekening|polis|assinatur|ap[óo]lice|conta)"#

    static func labeledReference(in lines: [String]) -> String? {
        let label = #"(?i)\b(?:invoice|receipt|order|transaction|fattura|ricevuta|ordine|facture|re[çc]u|commande|rechnung|quittung|bestellung|factura|recibo|pedido|factuur|bestelling|fatura|encomenda)\s*(?:number|no\.?|n[.º°o]?|nr\.?|num(?:ero|éro)?|id|#)\s*[:#]?\s*([A-Z0-9][A-Z0-9/_-]{3,39})\b"#
        let text = lines.joined(separator: "\n")
        let values = Set(lines.flatMap { line in rangedMatches(label, in: line).map { $0.groups[1] } }).filter { value in
            // A number the message also gives as the customer's, account's or contract's is not an event's.
            value.contains(where: \.isNumber) && text.range(of: contractWords + #"\w*\s*(?:\w{1,8}\.?\s*)?[:#]?\s*"# +
                                                             NSRegularExpression.escapedPattern(for: value), options: .regularExpression) == nil
        }
        return values.count == 1 ? values.first : nil
    }

    /// A number the message labels as the subscription's, policy's or contract's own. Nil unless exactly one.
    static func contractReference(in lines: [String]) -> String? {
        let label = #"(?i)\b(?:(?:subscription|policy|contract|membership)\s*(?:number|no\.?|nr\.?|id|#)|(?:numero|n\.?|n°)\s*(?:di\s+)?(?:abbonamento|polizza|contratto)|(?:abbonamento|polizza|contratto)\s*(?:n\.?|n°|nr\.?|numero)|(?:n°|num[ée]ro)\s*(?:d['’]|de\s+)?(?:abonnement|contrat|police)|(?:abonnement|vertrags|policen|versicherungs(?:schein)?)nummer|(?:n[úu]mero|n\.?º)\s*de\s*(?:suscripci[óo]n|p[óo]liza|contrato|ap[óo]lice|assinatura)|(?:abonnements|polis|contract)nummer)\s*[:#]?\s*([A-Z0-9][A-Z0-9/_.-]{3,39})\b"#
        let values = Set(lines.compactMap { line in firstMatch(label, in: line).map { $0[1] } }.filter { $0.contains(where: \.isNumber) })
        return values.count == 1 ? values.first : nil
    }

    /// The item a store receipt prices at `amount`: its line without the price, period and separators,
    /// or the nearest name above an amount printed on its own line.
    static func itemName(pricedAt amount: String, occurrences: [Occurrence], document: Document) -> String? {
        guard let printed = moneyTokens(in: amount, allowBare: true).first,
              let found = occurrences.first(where: { $0.money.value == printed.value && !isTotalLine($0.label) }) else { return nil }
        func name(_ text: String) -> String? {
            var value = text.replacingRegex(#"\([^()]*\)"#, with: " ")
            for money in rangedMoney(in: value, allowBare: true).reversed() { value.removeSubrange(money.range) }
            value = value.components(separatedBy: CharacterSet(charactersIn: "–—|·")).first ?? value
            value = value.components(separatedBy: " - ").first ?? value
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            guard (2...60).contains(trimmed.count), trimmed.contains(where: \.isLetter), !hasClue(trimmed),
                  !MerchantResolver.isUnknown(MerchantResolver.identity(named: trimmed, sender: document.sender)) else { return nil }
            return trimmed
        }
        if let own = name(found.label) { return own }
        for line in stride(from: found.line - 1, through: max(0, found.line - 3), by: -1) {
            if let above = name(document.lines[line]), !isFooter(document.lines[line]) { return above }
        }
        return nil
    }

    /// The business named in "receipt from X", "pagamento a X" and similar phrases, when it is not the sender's own label.
    static func businessNamed(in document: Document) -> String? {
        let pattern = #"\b(?i:receipt|invoice|payment|order|subscription|ricevuta|fattura|pagamento|ordine|abbonamento|re[çc]u|facture|paiement|commande|abonnement|quittung|rechnung|zahlung|bestellung|recibo|factura|pago|pedido|suscripci[óo]n|ontvangstbewijs|factuur|betaling|bestelling|fatura|assinatura)\s+(?i:from|to|with|da|a|di|de|du|à|von|an|bei|van|aan|bij|del)\s+([A-Z0-9][\w&.'’+-]*(?:\s+[A-Z0-9][\w&.'’+-]*){0,3})"#
        let label = MerchantResolver.parseSender(document.sender).map { domainLabel($0.domain) } ?? ""
        for line in [document.subject] + document.lines {
            guard let name = firstMatch(pattern, in: line)?[1].trimmingCharacters(in: .punctuationCharacters) else { continue }
            let key = compact(name)
            if key.count >= 2, label.isEmpty || !key.contains(label),
               !MerchantResolver.isUnknown(MerchantResolver.identity(named: name, sender: document.sender)) { return name }
        }
        return nil
    }

    /// A standalone receipt has no sender. Only trust a heading corroborated by the
    /// receipt's own issuer or subscription wording, never a plan or a billing address.
    static func printedMerchant(in document: Document) -> String? {
        guard let first = document.lines.first,
              let heading = clean(first.replacingRegex(#"(?i)\s+paid$"#, with: "")) else { return nil }
        let pattern = #"(?i)^(?:thank you for subscribing to|receipt from|invoice from|sold by|merchant:)\s+(.+?)[.!]?$"#
        let names = document.lines.compactMap { firstMatch(pattern, in: $0)?[1] }
        let key = fold(heading)
        guard !names.isEmpty, names.allSatisfy({ fold($0) == key }), !hasClue(heading),
              !isReader(heading, readers: readerNames(in: document)) else { return nil }
        return heading
    }

    // MARK: - Line roles (folded text, all supported languages)

    static let clue = #"subscri|abonn|abbonam|suscrip|assinatur|lidmaatschap|mitglied|membership|tesser|renew|rinnov|renouvel|verlang|renova|verleng|trial|prova|essai|probe|prueba|proef|teste|gratuit|gratis|invoice|fattur|factur|rechnung|fatura|receipt|ricevut|recu\b|quittung|recibo|ontvangst|total|totaal|gesamt|summe|importo|importe|montant|betrag|bedrag|valor|paid|pagat|paye|bezahlt|pagado|betaald|pago\b|charge|addebit|preleve|prelevement|abbuch|abgebucht|cobr|afschrijv|debito|cancel|annul|disdett|resili|kundig|opgezegd|opzeg|expir|scad|abgelaufen|caduc|verlopen|refund|rimbors|rembours|erstatt|reembols|terugbetal|reemb|estorn|price|prezzo|prix|preis|precio|prijs|preco|tarif|month|mese|mensil|mois|mensuel|monat|mensual|maand|mensal|year|annu|jahr|jahrl|ano\b|anual|jaar|week|settiman|semaine|woche|semana|due|echeance|fallig|vencim|verval|next|prossim|prochain|nachst|proxim|volgend|until|fino al|jusqu|bis zum|hasta|tot en met|ate\b|order|ordine|commande|bestell|pedido|plan\b|piano|forfait|abo\b|mandat|lastschrift|sepa|welcome|benvenut|bienvenue|willkommen|bienvenid|welkom|bem-vind"#
    static let footer = #"unsubscri|disiscri|desinscri|desabonn|abmelden|abbestellen|darse de baja|cancelar la suscripcion a (?:este|estos|nuestro)|uitschrijven|afmelden|ricevi questa (?:e-?mail|newsletter|comunicazione|mail) perche|you(?:'re| are) receiving this (?:e-?mail|email|message|newsletter) because|you received this (?:e-?mail|email|message) because|vous recevez (?:cet|ce) (?:e-?mail|email|message|courriel) (?:car|parce)|sie erhalten diese (?:e-?mail|nachricht|newsletter)|du erhaltst diese (?:e-?mail|nachricht)|recibes este (?:correo|email|e-?mail|mensaje) (?:porque|ya que)|je ontvangt deze (?:e-?mail|nieuwsbrief|mail) omdat|u ontvangt deze (?:e-?mail|nieuwsbrief|mail) omdat|(?:voce )?recebe(?:u)? este (?:e-?mail|email) porque|annulla(?:re)? l'iscrizione|cancella(?:re)? l'iscrizione|non (?:vuoi|desideri) piu ricevere|no longer wish to receive|cancelar subscricao|descadastr|privacy|datenschutz|privacidad|privacidade|confidentialite|informativa|copyright|©|all rights reserved|tutti i diritti|tous droits|alle rechte|todos los derechos|alle rechten|todos os direitos|this email was sent|questa email|cet e-mail|diese e-mail|este correo|deze e-mail|este e-mail|view in browser|visualizza nel browser|afficher dans le navigateur|im browser|ver en el navegador|bekijk in je browser"#

    static func hasClue(_ line: String) -> Bool {
        fold(line).regexRange(clue) != nil
    }

    /// "Vous recevez cette lettre car…", "You're getting this because…", "Sie erhalten diesen Newsletter, weil…": why the
    /// mail was sent, in any of the supported languages.
    static let whyReceived = #"\b(?:receiv\w*|getting|recev\w*|recoi\w*|ricev\w*|erhalt\w*|bekomm\w*|recib\w*|ontvang\w*|krijg\w*|recebe\w*)\s+(?:this|these|cette|ce|cet|ces|questa|questo|queste|diese\w*|este|esta|estos|deze|dit|esta|este)?\s*(?:\w+\s+){0,2}(?:because|car|parce|puisque|perche|poiche|in quanto|weil|da|porque|ya que|omdat|aangezien|pois)\b"#

    static func isFooter(_ line: String) -> Bool {
        isFooterFolded(fold(line))
    }

    static func isFooterFolded(_ folded: String) -> Bool {
        folded.matchesRegex(footer) || folded.matchesRegex(whyReceived)
    }

    static func isTotalLine(_ line: String) -> Bool {
        let total = #"\b(?:total\w*|grand total|gesamt\w*|summe|endbetrag|rechnungsbetrag|zahlbetrag|amount (?:paid|due|charged|to pay)|you paid|paid|charged|importo\w*|pagat[oi]|addebitat[oi]|da pagare|montant|paye|preleve|a payer|betrag|bezahlt|abgebucht|zu zahlen|pagado|cobrado|importe|a pagar|cargo|bedrag|betaald|te betalen|afgeschreven|totaal|valor|pago|cobranca|due)\b"#
        return fold(line).regexRange(total) != nil
    }

    static func isSecondaryLine(_ line: String) -> Bool {
        let folded = fold(line)
        let partial = #"\b(?:sub-?total\w*|sous-total|zwischensumme|subtotaal|(?<!\.)net(?:to)?(?:betrag)?(?!\.\w)|nettobetrag|imponibile|base imponible|hors taxes?|ht|excl\w*|exkl\w*|esclus\w*|sin iva|zonder btw|sem iva|balance|saldo|solde|guthaben|kontostand|credit\w*|credito|gutschrift|tegoed|discount|sconto|remise|rabatt|descuento|korting|desconto|you save|risparmi\w*|economisez|sparen|ahorra\w*|bespaar\w*|poupa\w*|shipping|spedizione|livraison|versand|envio|verzend\w*|portes|postage|delivery fee|booking fee|deposit|cauzione|caution|kaution|fianza|borg)\b"#
        let tax = #"\b(?:vat|tax\w*|sales tax|tva|iva|mwst|ust|btw|imposta|impuesto|imposto|taxe)\b"#
        let inclusive = #"\b(?:incl\w*|inkl\w*|inclus\w*|compres\w*|ttc|incluid\w*|inclusief|includ\w*)\b"#
        if folded.regexRange(partial) != nil { return true }
        return folded.regexRange(tax) != nil && folded.regexRange(inclusive) == nil
    }

    // MARK: - Amounts

    static let currencyCodes = #"EUR|USD|GBP|CHF|CAD|AUD|NZD|JPY|SEK|NOK|DKK|PLN|CZK|HUF|BRL|MXN|INR|RON|BGN|TRY|ZAR|HKD|SGD|CNY|ARS|CLP|COP|PEN"#
    static let currencyMarker = #"(?:US\$|CA\$|C\$|AU\$|A\$|NZ\$|HK\$|S\$|R\$|[€£$¥₹]|\b(?:\#(currencyCodes))\b|\bFr\.|\bkr\.?|zł|\b[Ee]uros?\b)"#
    /// A number grouped only by marks that cannot be a gap between cells: "1.234,56", "1,234.56", "1'234", "12,99".
    static let number = #"(?<![\d.,])(?:\d{1,3}(?:[.,']\d{3})+|\d+)(?:[.,]\d{1,2})?(?:[.,][-–])?(?![\d]|[.,]\d)"#
    /// A number grouped by a single space ("1 234,56"): read only right next to a currency marker, never across a gap.
    static let spacedNumber = #"(?<![\d.,]|\d[ \x{00A0}\x{202F}])\d{1,3}(?:[ \x{00A0}\x{202F}]\d{3})+(?:[.,]\d{1,2})?(?![\d]|[.,]\d|[ \x{00A0}\x{202F}]\d)"#

    /// Amounts printed in a line. A bare number counts only with `allowBare`, or with decimals.
    static func moneyTokens(in line: String, allowBare: Bool = false) -> [Money] {
        rangedMoney(in: line, allowBare: allowBare).map(\.money)
    }

    static func rangedMoney(in line: String, allowBare: Bool, keepUnits: Bool = false) -> [(money: Money, range: Range<String.Index>)] {
        let amount = #"(?:\#(spacedNumber)|\#(number))"#
        let marked = #"(?:(\#(currencyMarker))[ \x{00A0}\x{202F}]{0,2}(\#(amount))|(\#(amount))[ \x{00A0}\x{202F}]{0,2}(\#(currencyMarker)))"#
        var found = [(money: Money, range: Range<String.Index>)]()
        for match in rangedMatches(marked, in: line) {
            let (marker, digits) = match.groups[2].isEmpty ? (match.groups[4], match.groups[3]) : (match.groups[1], match.groups[2])
            guard let value = decimal(digits), keepUnits || !isUnitPrice(value, range: match.range, in: line) else { continue }
            found.append((Money(value: value, currency: canonical(marker), hasDecimals: digits.contains { $0 == "," || $0 == "." }), match.range))
        }
        let covered = found.map(\.range)
        for match in rangedMatches(number, in: line) where !covered.contains(where: { $0.overlaps(match.range) }) {
            let digits = match.groups[0]
            let decimals = digits.regexRange(#"[.,]\d{2}$"#) != nil
            guard allowBare || decimals, let value = decimal(digits), !isUnitPrice(value, range: match.range, in: line) else { continue }
            found.append((Money(value: value, currency: nil, hasDecimals: decimals, hasMarker: false), match.range))
        }
        return found.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    /// A rate per unit ("0,142 €/kWh", "€1.50 per hour", "3 hours × €1.50") or a sub-cent price: never the amount of an event.
    static func isUnitPrice(_ value: Decimal, range: Range<String.Index>, in line: String) -> Bool {
        var cents = value * 100, whole = Decimal()
        NSDecimalRound(&whole, &cents, 0, .plain)
        if whole != cents { return true }
        let after = fold(String(line[range.upperBound...].prefix(24)))
        let before = fold(String(line[..<range.lowerBound].suffix(12)))
        let unit = #"^\s*(?:/\s*|all'|(?:per|al|alla|a|pro|par|por|je|para|each|ciascun\w*)\s+)(?:kwh|kw|smc|m3|m³|mc|gb|mb|tb|min\w*|km|sms|mms|h|hr|hrs|hours?|ora|ore|heure|stunde|hora|uur|seat|posto|user|utente|utilisateur|nutzer|benutzer|usuario|gebruiker|utilizador|license|licenza|litr\w*|liter|l|kg|unit\w*|unita|pezzo|stuck|stk|page|pagina|giorno|day|jour|tag|dia|dag|notte|night|nuit|nacht|noche)\b"#
        let times = #"(?:(?:^|[\s\d])[×x*]|\bqty\.? ?\d+\s*@)\s*$"#
        return after.regexRange(unit) != nil || before.regexRange(times) != nil
    }

    /// Values the message prints only as rates per unit or sub-cent prices.
    static func unitRates(in document: Document) -> Set<Decimal> {
        Set(document.lines.flatMap { line -> [Decimal] in
            let kept = rangedMoney(in: line, allowBare: false).map(\.range)
            return rangedMoney(in: line, allowBare: false, keepUnits: true).filter { !kept.contains($0.range) }.map(\.money.value)
        })
    }

    /// Reads "1.234,56", "1,234.56", "12,99", "1 234", "12,-" in any of the supported conventions.
    static func decimal(_ raw: String) -> Decimal? {
        var digits = raw.replacingRegex(#"[.,][-–]$"#, with: "")
            .filter { !" \u{00A0}\u{202F}'".contains($0) }
        let dots = digits.filter { $0 == "." }.count
        let commas = digits.filter { $0 == "," }.count
        if dots > 0 && commas > 0, let last = digits.lastIndex(where: { $0 == "." || $0 == "," }) {
            let fraction = digits[digits.index(after: last)...]
            digits = digits[..<last].filter(\.isNumber) + "." + fraction
        } else if dots + commas == 1, let mark = digits.firstIndex(where: { $0 == "." || $0 == "," }) {
            let fraction = digits[digits.index(after: mark)...]
            // "1.299" is a thousand; "0,142" (a rate) is a decimal.
            let whole = digits[..<mark]
            digits = fraction.count == 3 && whole.contains(where: { $0 != "0" }) ? digits.filter(\.isNumber) : whole + "." + fraction
        } else {
            digits = digits.filter(\.isNumber)
        }
        guard !digits.isEmpty else { return nil }
        return Decimal(string: digits, locale: Locale(identifier: "en_US_POSIX"))
    }

    // MARK: - Billing periods

    /// Periods whose phrases contain a shorter period's words ("semi-annual", "twice a year"): read
    /// first and removed from the text before the others are looked for.
    static let compoundCyclePatterns: [(BillingCycle, String)] = [
        (.custom(months: 2), #"\b(?:bi-?monthly|two-monthly|every (?:2|two) months|every other month|bimestral\w*|bimestriel\w*|ogni (?:2|due) mesi|a bimestre|al bimestre|per bimestre|tous les (?:2|deux) mois|zweimonatlich\w*|alle (?:2|zwei) monate|cada (?:2|dos) meses|tweemaandelijks\w*|elke (?:2|twee) maanden|a cada (?:2|dois) meses|de (?:2|dois) em (?:2|dois) meses)\b"#),
        (.custom(months: 6), #"\b(?:semi-?annual\w*|half-?yearly|twice a year|every (?:6|six) months|semestral\w*|semestrale|semestriel\w*|ogni (?:6|sei) mesi|a semestre|al semestre|per semestre|tous les (?:6|six) mois|halbjahrlich\w*|alle (?:6|sechs) monate|cada (?:6|seis) meses|halfjaarlijks\w*|elke (?:6|zes) maanden|a cada (?:6|seis) meses|de (?:6|seis) em (?:6|seis) meses)\b"#)
    ]

    static let cyclePatterns: [(BillingCycle, String)] = [
        (.everyFourWeeks, #"\b(?:4|four|quattro|quatre|vier|cuatro|quatro)[ -](?:weeks?|settimane|semaines|wochen|semanas|weken)\b|\b28 (?:days|giorni|jours|tage|dias|dagen)\b|vierwochentlich|4-wochentlich|/\s*4\s*(?:wk|weeks?|sett|sem|wo)"#),
        (.everyTwoYears, #"\b(?:every|ogni|tous les|alle|cada|elke|a cada) (?:2|two|due|deux|zwei|dos|twee|dois) (?:years|anni|ans|jahre|anos|anos|jaar)\b|\bbienn|\bzweijahrlich|\btweejaarlijks|\bbisannu"#),
        (.weekly, #"\b(?:weekly|per week|a week|every week|each week|settimanal\w*|a settimana|ogni settimana|hebdomadaire|par semaine|chaque semaine|wochentlich|pro woche|semanal\w*|por semana|a la semana|wekelijks|per week)\b|/\s*(?:wk|week|settimana|semaine|woche|semana)\b"#),
        (.monthly, #"\b(?:monthly|per month|a month|every month|each month|month-to-month|mensil\w*|al mese|ogni mese|mensuel\w*|par mois|chaque mois|monatlich\w*|pro monat|im monat|jeden monat|mensual\w*|al mes|por mes|cada mes|maandelijks|per maand|elke maand|mensal\w*|por mes|ao mes|todo mes|todos os meses|mensalidade|monatsabo\w*|monatsbeitrag|maandabonnement\w*)\b|/\s*(?:mo|month|mese|mois|monat|mes|maand|mnd)\b"#),
        (.quarterly, #"\b(?:quarterly|per quarter|every (?:3|three) months|trimestral\w*|trimestrale|trimestriel\w*|vierteljahrlich|quartalsweise|pro quartal|per kwartaal|driemaandelijks|ogni (?:3|tre) mesi|tous les (?:3|trois) mois|cada (?:3|tres|tres) meses|alle (?:3|drei) monate)\b"#),
        (.yearly, #"\b(?:yearly|annual|annually|per year|a year|every year|each year|another year|(?:1|one|un|uno|ein|um|een) (?:year|anno|an|jahr|ano|jaar)|jahresabo\w*|jahresbeitrag|jahresmitgliedschaft|jaarabonnement\w*|per anno|un altro anno|annee supplementaire|weiteres jahr|otro ano|nog een jaar|mais um ano|annual\w*|annuale|annuo|annua|all'anno|ogni anno|annuel\w*|par an|chaque annee|jahrlich\w*|pro jahr|im jahr|anual\w*|al ano|por ano|cada ano|jaarlijks|per jaar|ao ano)\b|/\s*(?:yr|year|anno|an|jahr|ano|jaar)\b"#)
    ]

    /// Billing periods the text states, in any supported language.
    static func cycleCues(in text: String) -> Set<BillingCycle> {
        var folded = fold(text).replacingOccurrences(of: "’", with: "'")
        var found = Set<BillingCycle>()
        for (cycle, pattern) in compoundCyclePatterns where folded.regexRange(pattern) != nil {
            found.insert(cycle)
            folded = folded.replacingRegex(pattern, with: " ")
        }
        for (cycle, pattern) in cyclePatterns where folded.regexRange(pattern) != nil {
            found.insert(cycle)
        }
        // "renewed for 12 months", "412,50 € per 12 mesi": a duration states the cycle on a line that states no other,
        // unless it is a minimum term or the length of an offer.
        let duration = #"\b(?:for|per|fur|pour|por|voor|para|durante)\s+(?:(?:the|i|les|die|los|de|os|another|altri|altre)\s+)?(?:next |prossimi |nachsten |prochains |proximos |volgende )?(\d{1,2}|one|three|six|twelve|un|uno|tre|sei|dodici|trois|douze|einen|ein|drei|sechs|zwolf|tres|seis|doce|een|drie|zes|twaalf|um|doze)\s+(?:months?|mesi|mese|mois|monate?n?|meses|mes|maand(?:en)?)\b"#
        let planDuration = #"\b(?:subscri\w*|abbonament\w*|abonnement\w*|abo|suscripcion\w*|assinatura\w*|lidmaatschap\w*|plan|piano|pass|forfait|pack|pacchetto)\s+(?:di\s+|de\s+)?(\d{1,2}|one|three|six|twelve|un|uno|tre|sei|dodici|trois|douze|einen|ein|drei|sechs|zwolf|tres|seis|doce|een|drie|zes|twaalf|um|doze)\s+(?:months?|mesi|mese|mois|monate?n?|meses|mes|maand(?:en)?)\b"#
        let term = #"\b(?:minimum|minim[ao]|minimale|mindest\w*|commitment|impegno|vincolo|engagement|permanencia|looptijd|fidelizac\w*|laufzeit|vertragsdauer|durata|duree|duracion|duracao|contract term|term of)\b"#
        let words = ["one": 1, "un": 1, "uno": 1, "einen": 1, "ein": 1, "een": 1, "um": 1, "three": 3, "tre": 3, "trois": 3, "drei": 3,
                     "tres": 3, "drie": 3, "six": 6, "sei": 6, "sechs": 6, "seis": 6, "zes": 6, "twelve": 12, "dodici": 12,
                     "douze": 12, "zwolf": 12, "doce": 12, "twaalf": 12, "doze": 12]
        for line in folded.components(separatedBy: "\n") where cyclePatterns.allSatisfy({ line.regexRange($0.1) == nil }) {
            // A policy states its period with "durata 12 mesi"; elsewhere a term is a minimum commitment.
            let policyDuration = #"\b(?:durata|duree|dauer|laufzeit|duracion|duracao|looptijd|term|period|periodo|periode|zeitraum)\b[^\d\n]{0,30}?(\d{1,2}|one|twelve|dodici|douze|zwolf|doce|twaalf|doze)\s+(?:months?|mesi|mese|mois|monate?n?|meses|mes|maand(?:en)?)\b"#
            let policy = #"\b(?:polizz\w*|copertura|policy|coverage|police|versicherung\w*|poliza|polis|apolice|assicuraz\w*|insurance|assurance|seguro|verzekering)\b"#
            guard line.regexRange(term) == nil || line.regexRange(policy) != nil,
                  line.regexRange(introductoryCue) == nil,
                  let match = firstMatch(duration, in: line) ?? firstMatch(planDuration, in: line) ??
                    (line.regexRange(policy) != nil ? firstMatch(policyDuration, in: line) : nil),
                  let months = Int(match[1]) ?? words[match[1]] else { continue }
            switch months {
            case 1: found.insert(.monthly)
            case 3: found.insert(.quarterly)
            case 12: found.insert(.yearly)
            case 24: found.insert(.everyTwoYears)
            case 2...36: found.insert(.custom(months: months))
            default: break
            }
        }
        return found
    }

    // MARK: - Dates

    static let monthNames: [String: Int] = {
        let names: [[String]] = [
            ["january", "gennaio", "janvier", "januar", "janner", "enero", "januari", "janeiro"],
            ["february", "febbraio", "fevrier", "februar", "febrero", "februari", "fevereiro"],
            ["march", "marzo", "mars", "marz", "maart", "marco"],
            ["april", "aprile", "avril", "abril"],
            ["may", "maggio", "mai", "mayo", "mei", "maio"],
            ["june", "giugno", "juin", "juni", "junio", "junho"],
            ["july", "luglio", "juillet", "juli", "julio", "julho"],
            ["august", "agosto", "aout", "augustus"],
            ["september", "settembre", "septembre", "septiembre", "setiembre", "setembro"],
            ["october", "ottobre", "octobre", "oktober", "octubre", "outubro"],
            ["november", "novembre", "noviembre", "novembro"],
            ["december", "dicembre", "decembre", "dezember", "diciembre", "dezembro"]
        ]
        var table = [String: Int]()
        for (index, list) in names.enumerated() { for name in list { table[name] = index + 1 } }
        let abbreviations: [String: Int] = ["jan": 1, "gen": 1, "janv": 1, "ene": 1, "feb": 2, "fev": 2, "fevr": 2, "mar": 3, "mrt": 3,
                                            "apr": 4, "avr": 4, "abr": 4, "mag": 5, "jun": 6, "giu": 6, "jul": 7, "lug": 7, "juil": 7,
                                            "aug": 8, "ago": 8, "sep": 9, "sept": 9, "set": 9, "oct": 10, "ott": 10, "okt": 10, "out": 10,
                                            "nov": 11, "dec": 12, "dic": 12, "dez": 12]
        return table.merging(abbreviations) { first, _ in first }
    }()

    static var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    /// Parses a date as printed in any supported language. The printed day, month and year
    /// must also appear in the message, so a computed or invented date is rejected.
    static func parseDate(_ raw: String?, in document: Document, future: Bool) -> Date? {
        guard let raw, let date = parseDate(raw, language: document.language, monthFirst: prefersMonthFirst(document),
                                            near: document.date, future: future) else { return nil }
        let numbers = Set(rangedMatches(#"\d+"#, in: document.subject + "\n" + document.text).compactMap { Int($0.groups[0]) })
        let printed = rangedMatches(#"\d+"#, in: raw).compactMap { Int($0.groups[0]) }
        guard printed.allSatisfy({ numbers.contains($0) || ($0 < 100 && numbers.contains($0 + 2000)) }) else { return nil }
        return date
    }

    static func parseDate(_ raw: String, language: String, monthFirst: Bool, near reference: Date, future: Bool) -> Date? {
        let text = fold(raw).replacingRegex(#"(\d+)\s*(?:st|nd|rd|th|er|eme|e|º|ª|°|o|a)\b\.?"#, with: "$1")
        func make(_ year: Int?, _ month: Int, _ day: Int) -> Date? {
            guard (1...12).contains(month), (1...31).contains(day) else { return nil }
            let years: [Int]
            if let year {
                years = [year < 100 ? 2000 + year : year]
            } else {
                let base = utc.component(.year, from: reference)
                years = [base - 1, base, base + 1]
            }
            let candidates = years.compactMap { year -> Date? in
                let components = DateComponents(calendar: utc, timeZone: utc.timeZone, year: year, month: month, day: day)
                return components.isValidDate ? components.date : nil
            }
            guard year == nil else { return candidates.first }
            // A year-less date points at the nearest occurrence on the expected side of the message.
            let floor = reference.addingTimeInterval(-31 * 86_400)
            return future ? candidates.first { $0 >= floor } : candidates.last { $0 <= reference.addingTimeInterval(86_400) }
        }
        if let iso = firstMatch(#"\b(\d{4})[-/.](\d{1,2})[-/.](\d{1,2})\b"#, in: text) {
            return make(Int(iso[1]), Int(iso[2]) ?? 0, Int(iso[3]) ?? 0)
        }
        if let numeric = firstMatch(#"\b(\d{1,2})[/.\-](\d{1,2})(?:[/.\-](\d{4}|\d{2}))?\b"#, in: text) {
            let first = Int(numeric[1]) ?? 0, second = Int(numeric[2]) ?? 0
            let year = numeric[3].isEmpty ? nil : Int(numeric[3])
            if first > 12 { return make(year, second, first) }
            if second > 12 { return make(year, first, second) }
            return monthFirst ? make(year, first, second) : make(year, second, first)
        }
        let words = rangedMatches(#"\p{L}+|\d+"#, in: text).map { $0.groups[0] }
        guard let monthMatch = words.enumerated().lazy.compactMap({ index, word -> (index: Int, month: Int)? in
            if let exact = monthNames[word] { return (index, exact) }
            guard word.count >= 3 else { return nil }
            let hits = Set(monthNames.filter { $0.key.count > 3 && $0.key.hasPrefix(word) }.map(\.value))
            return hits.count == 1 ? hits.first.map { (index, $0) } : nil
        }).first else { return nil }
        let numbered = words.enumerated().compactMap { index, word in Int(word).map { (index: index, value: $0) } }
        let year = numbered.first { $0.value >= 1900 }?.value
        // Prefer a day token adjacent to the month name ("24 November", "November 24", "24 de noviembre"),
        // avoiding unrelated earlier numbers like "in 7 days on 24 November 2026".
        let dayCandidates = numbered.filter { (1...31).contains($0.value) }
        guard let day = dayCandidates.min(by: { abs($0.index - monthMatch.index) < abs($1.index - monthMatch.index) })?.value else {
            return nil
        }
        return make(year, monthMatch.month, day)
    }

    static func prefersMonthFirst(_ document: Document) -> Bool {
        guard document.language == "en" else { return false }
        let text = document.text
        return text.contains("$") && !text.contains("£") && !text.contains("€")
    }

    static func plausible(_ date: Date, after reference: Date, from lower: Int, to upper: Int) -> Bool {
        let days = date.timeIntervalSince(reference) / 86_400
        return days >= Double(lower) && days <= Double(upper)
    }

    // MARK: - Regex

    static func firstMatch(_ pattern: String, in text: String) -> [String]? {
        MailRegex.firstMatch(pattern, in: text)
    }

    static func rangedMatches(_ pattern: String, in text: String) -> [(range: Range<String.Index>, groups: [String])] {
        MailRegex.rangedMatches(pattern, in: text)
    }
}
