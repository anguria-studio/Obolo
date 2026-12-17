import Foundation
import OboloCore

extension MailExtraction {
    // MARK: - Offers, charge dates, service periods, products

    /// A line that invites the reader to buy, upgrade, try or come back, in any supported language.
    static func isInvitation(_ line: String) -> Bool {
        isInvitationFolded(fold(line))
    }

    static func isInvitationFolded(_ folded: String) -> Bool {
        let invite = #"\b(?:upgrade (?:to|now|today)|switch to|try (?:it|now|free|for|premium|pro)|get (?:premium|pro|plus|\d+ ?%)|start (?:your|a) free trial|subscribe (?:now|today)|join (?:now|today)|claim (?:your|the)|unlock|don.t miss|come back|passa (?:a|al|alla|ora)|scopri|approfitta|abbonati (?:ora|subito|a)|attiva (?:ora|subito)|prova (?:ora|gratis|subito)|torna (?:da noi|su)|non perdere|passez (?:a|au)|profitez|decouvrez|abonnez-vous|essayez|revenez|ne manquez pas|jetzt (?:upgraden|wechseln|abonnieren|testen|sichern|entdecken|zugreifen)|wechsle (?:zu|jetzt)|sichere dir|hol dir|entdecke|teste jetzt|komm zuruck|mejora a|pasate a|aprovecha|suscribete|hazte|descubre|prueba (?:ahora|gratis)|vuelve|no te pierdas|upgrade naar|stap over|profiteer|ontdek|probeer|word (?:nu )?lid|kom terug|mis het niet|mude para|aproveite|assine (?:ja|agora)|experimente|descubra|volte|nao perca|(?:offer|deal) (?:valid|ends)|offerta valida|offre valable|angebot gultig|oferta valida|aanbieding geldig|only until|solo fino a|seulement jusqu|nur bis|solo hasta|alleen tot|so ate|limited time|tempo limitato|duree limitee|zeitlich begrenzt|tiempo limitado|beperkte tijd|shop now|buy now|order now|acquista ora|compra ora|jetzt (?:kaufen|bestellen|shoppen)|achetez|commandez|compra ahora|bestel nu|koop nu|shop nu|compre agora|free shipping on|spedizione gratuita|livraison gratuite|kostenloser versand|envio gratis|gratis verzending|frete gratis)\b|\b(?:only|solo|seulement|nur|slechts|apenas|just)\s+(?:€|\$|£|\d)[^\n]{0,40}\b(?:instead of|invece di|au lieu de|statt|en lugar de|en vez de|in plaats van|em vez de)\b|\d+ ?% (?:off|di sconto|de remise|rabatt|de descuento|korting|de desconto)"#
        // "da € 58", "from $5", "à partir de 9 €", "ab 4 €", "desde", "vanaf": a starting price; "from X to Y" is a change.
        let starting = #"\b(?:from|starting (?:at|from)|da|a partire da|des|a partir de|ab|desde|vanaf|apenas)\s+(?:[€$£]\s?\d|\d[\d.,]*\s?(?:€|eur\b|euro))(?![^\n]{0,20}\b(?:to|a|al|auf|zu|naar|tot|para|hasta|bis)\s+(?:[€$£]\s?)?\d)"#
        return folded.matchesRegex(invite) || folded.matchesRegex(starting)
    }

    /// A statement that something happened, or is scheduled, on the reader's own account.
    static func statesAccountEvent(_ text: String) -> Bool {
        let event = #"\b(?:paid|charged|debited|billed|refunded|renewed|activated|is (?:now )?active|has (?:started|begun|been)|you(?:'ve| have) (?:subscribed|joined|upgraded|signed up)|welcome to|thanks? (?:you )?for (?:your (?:order|payment|purchase|subscription)|subscribing|joining)|will be (?:charged|debited|billed|renewed|collected)|renews? (?:on|automatically)|is due|due date|payment due|amount due|your (?:receipt|invoice|order|bill|payment|trial)|receipt|invoice|order (?:number|confirmation|#)|cancell?ed|expired|has ended|failed|declined|pagat[oa]|addebitat[oa]|rinnovat[oa]|attivat[oa]|e attiv[oa]|iniziat[oa]|benvenut[oa]|grazie per (?:il tuo (?:ordine|pagamento|acquisto)|esserti (?:abbonat|iscritt)\w*)|ti sei abbonat\w*|sara addebitat\w*|verra addebitat\w*|si rinnov\w*|scadenza|da pagare|ricevuta|fattura|bolletta|ordine n|annullat[oa]|disdett[oa]|scadut[oa]|non riuscit[oa]|rifiutat[oa]|paye|preleve|debite|renouvele|est actif|a commence|bienvenue|merci pour (?:votre (?:commande|paiement|achat|abonnement)|votre confiance)|vous etes (?:abonne|inscrit)|sera preleve|sera renouvele|se renouvelle|a payer|echeance|recu|facture|votre commande|resilie|annule|expire|echoue|refuse|bezahlt|abgebucht|belastet|eingezogen|verlangert|aktiviert|ist aktiv|hat begonnen|willkommen|danke fur (?:deine|ihre)|vielen dank fur (?:deine|ihre)|verlangert sich|fallig|zu zahlen|quittung|rechnung|(?:ihre|deine) bestellung|bestellnummer|gekundigt|storniert|abgelaufen|fehlgeschlagen|abgelehnt|pagad[oa]|cobrad[oa]|cargad[oa]|renovad[oa]|activad[oa]|esta activ[oa]|ha comenzado|bienvenid[oa]|gracias por (?:tu|su) (?:pedido|pago|compra|suscripcion)|te has suscrito|se cargara|se renovara|se renueva|vencimiento|a pagar|recibo|factura|pedido (?:n|no|numero|#)|tu pedido|cancelad[oa]|caducad[oa]|rechazad[oa]|betaald|afgeschreven|verlengd|geactiveerd|is actief|is gestart|welkom|bedankt voor je (?:bestelling|betaling|aankoop)|te betalen|vervaldatum|factuur|je bestelling|opgezegd|geannuleerd|verlopen|mislukt|cobrad[oa]|debitad[oa]|ativad[oa]|esta ativ[oa]|comecou|bem-vind[oa]|obrigad[oa] pel[oa] (?:sua )?(?:compra|pagamento|assinatura|pedido)|sera (?:cobrad|debitad|renovad)\w*|vencimento|fatura|seu pedido|expirou|recusad[oa])\b"#
        return fold(text).regexRange(event) != nil
    }

    /// A promotion: it invites the reader to buy (or is a newsletter) and states nothing about their account.
    static func isOfferOnly(_ document: Document, invitations: Set<Int>) -> Bool {
        let newsletter = #"\b(?:newsletter|nieuwsbrief|boletin|boletim|notiziario|infolettre|lettre d'information|rundbrief)\b"#
        let promotes = !invitations.isEmpty || fold(document.text).regexRange(newsletter) != nil
        guard promotes, !statesOwnAccountEvent(document) else { return false }
        let statements = document.lines.indices.filter {
            !invitations.contains($0) && !isFooter(document.lines[$0]) && fold(document.lines[$0]).regexRange(newsletter) == nil
        }.map { document.lines[$0] }
        return !statesAccountEvent(([document.subject] + statements).joined(separator: "\n"))
    }

    /// A first or next charge date the message states ("the first debit is on 4 April"), when the model gave none.
    static func statedChargeDate(in document: Document) -> Date? {
        let cue = #"\b(?:first (?:payment|charge|billing|debit)|(?:you'll|you will|will) be (?:charged|billed|debited|collected)(?: on)?|(?:we'll|we will) (?:collect|charge|debit)(?: it| this| the amount| your \w+)?(?: by direct debit)?(?: on)?|renews? (?:automatically )?on|next (?:payment|charge|billing)(?: date)?|prim[oa] (?:addebito|pagamento|rata)|addebito .{0,20}\b(?:il|dal)|prossimo (?:addebito|pagamento|rinnovo)|premier (?:prelevement|paiement)|preleve le|prochain (?:prelevement|paiement)|erste (?:abbuchung|zahlung|belastung|lastschrift)|nachste (?:abbuchung|zahlung)|abgebucht am|primer (?:cargo|cobro|pago)|proximo (?:cargo|cobro|pago)|se cargara el|eerste (?:afschrijving|betaling|incasso)|volgende (?:afschrijving|betaling)|afgeschreven op|primeira cobranca|primeiro pagamento|proxima cobranca|sera cobrad\w* em|(?:wird|werden) (?:am|zum)(?=.{0,40}\b(?:abgebucht|eingezogen|belastet))|(?:begins|starts|renews|billed|charged)\b.{0,40}\b(?:starting|beginning|from|on)|starting on|beginning on|next (?:renewal|due date|expiry|expiration)(?: date)?|renewal date|prossim[oa] (?:scadenza|rinnovo)|data di (?:rinnovo|scadenza)|prochaine? (?:echeance|renouvellement|date de renouvellement)|date de renouvellement|nachste (?:verlangerung|falligkeit)|verlangerungsdatum|proxima (?:renovacion|renovacao|fecha de renovacion)|fecha de renovacion|volgende (?:verlenging|vervaldatum)|verlengingsdatum|data de renovacao)\b"#
        for line in document.lines {
            let folded = fold(line)
            guard let found = folded.regexRange(cue) else { continue }
            let rest = String(folded[found.upperBound...].prefix(60))
            guard rest.regexRange(#"\d"#) != nil,
                  let date = parseDate(rest, in: document, future: true) else { continue }
            return date
        }
        return nil
    }

    /// The date a free or trial period ends: "your free trial ends on 5 December", "la prova gratuita termina il 5/12",
    /// "votre essai se termine le 5 décembre", "Ihr Testzeitraum endet am 05.12.", "tu prueba termina el 5 de diciembre".
    static func trialEndDate(in document: Document) -> Date? {
        let end = #"\b(?:trial|prova|periodo di prova|essai|probe\w*|testzeitraum|testphase|prueba|periodo de prueba|proef\w*|teste|periodo de teste)\b.{0,40}\b(?:ends|will end|expires|will expire|finishes|termina|terminera|scade|scadra|finisce|se termine|se terminera|prend fin|expire|endet|lauft\b.{0,30}\bab|finaliza|vence|acaba|eindigt|verloopt|stopt|expira)\b"#
        for line in document.lines where !isFooter(line) && !isInvitation(line) {
            let folded = fold(line)
            guard let found = folded.regexRange(end) else { continue }
            let rest = String(folded[found.upperBound...].prefix(40))
            guard rest.regexRange(#"\d"#) != nil, let date = parseDate(rest, in: document, future: true) else { continue }
            return date
        }
        return nil
    }

    /// "Addebito sul tuo conto il 15 dicembre", "prélèvement le 15 décembre", "Abbuchung am 15.12.", "cargo el 15 de
    /// diciembre", "afschrijving op 15 december", "we'll collect it on 15 December": this money's debit date, when it is after
    /// the mail's own date and the mail says nothing was paid. A next renewal ("next payment on …") is not this money's date.
    static func statedFutureDebit(in document: Document) -> Date? {
        let text = document.subject + "\n" + document.text
        guard !statesPaid(text), !statesSettledRenewal(document) else { return nil }
        let debit = #"\b(?:addebit\w*|debit\w*|direct debit|collect\w*|charged on|will be charged|prelev\w*|abbuchung|abgebucht|abbuchen|einzug|eingezogen|lastschrift\w*|cargo|cargaremos|se cargara|cobro|cobraremos|afschrijving|afgeschreven|afschrijven|incasso|cobranca|sera cobrad\w*|debitad\w*)\b"#
        let next = #"\b(?:next|following|prossim\w*|successiv\w*|prochain\w*|suivant\w*|nachst\w*|folgend\w*|proxim\w*|siguiente|volgend\w*|seguinte|renew\w*|rinnov\w*|renouvel\w*|verlanger\w*|renova\w*|verleng\w*)\b"#
        for line in document.lines where !isFooter(line) && !isInvitation(line) {
            let folded = fold(line)
            guard folded.regexRange(next) == nil, !statesPaid(line) else { continue }
            for match in rangedMatches(debit, in: folded) {
                let rest = String(folded[match.range.upperBound...].prefix(50))
                guard rest.regexRange(#"\d"#) != nil,
                      let date = parseDate(rest, in: document, future: true) else { continue }
                // A date a few months ahead at most: a yearless date rolled into next year is a past one.
                if date > document.date, date < document.date.addingTimeInterval(120 * 86_400) { return date }
            }
        }
        return nil
    }

    /// A service period printed as a range ("Nov 17 – Dec 17, 2026", "01.02.2026 - 28.02.2026") states the cycle
    /// when it spans about a month or a year.
    static func servicePeriodCues(in document: Document) -> Set<BillingCycle> {
        let side = #"(\d{4}-\d{2}-\d{2}|\d{1,2}[/.]\d{1,2}[/.]\d{2,4}|\d{1,2}\.?\s*(?:de\s+)?\p{L}{3,}\.?(?:,?\s+(?:de\s+)?\d{4})?|\p{L}{3,}\.?\s+\d{1,2}(?:st|nd|rd|th)?(?:,?\s+\d{4})?)"#
        let range = side + #"\s*(?:–|—|-|to|until|al|au|bis|a|tot(?: en met)?|t/m|ate|até|hasta)\s*"# + side
        var found = Set<BillingCycle>()
        let monthFirst = prefersMonthFirst(document)
        for line in document.lines {
            for match in rangedMatches(range, in: line) {
                let end = match.groups[2]
                guard let year = firstMatch(#"\b(\d{4})\b"#, in: end)?[1],
                      let last = parseDate(end, language: document.language, monthFirst: monthFirst, near: document.date, future: false) else { continue }
                var start = match.groups[1]
                if firstMatch(#"\b\d{4}\b"#, in: start) == nil, start.regexRange(#"\p{L}"#) != nil { start += " " + year }
                guard var first = parseDate(start, language: document.language, monthFirst: monthFirst, near: document.date, future: false) else { continue }
                if first > last { first = utc.date(byAdding: .year, value: -1, to: first) ?? first }
                let days = Int((last.timeIntervalSince(first) / 86_400).rounded())
                if (27...31).contains(days) { found.insert(.monthly) }
                if (360...367).contains(days) { found.insert(.yearly) }
            }
        }
        return found
    }

    /// A product name worth keeping: a leading label ("Abbonamento: Comfort"), a trailing quantity or price
    /// ("— 3 hours × €1.50", "x2") and generic words removed; nil when nothing distinctive is left.
    static func productName(_ raw: String) -> String? {
        var value = raw
        for money in rangedMoney(in: value, allowBare: false).reversed() { value.removeSubrange(money.range) }
        value = value.replacingRegex(#"\s*(?:[–—|·]|\s-\s|\(\s*(?:qty|x|per)\b).*$"#, with: "", options: .caseInsensitive)
        value = value.replacingRegex(#"(?i)\s*(?:[×x]\s*\d+|\d+\s*[×x]|qty\.?\s*\d+|\d+\s*(?:hours?|ore|heures?|stunden|horas|uur|pcs|pz|stk))\s*$"#, with: "")
        value = value.replacingRegex(#"^[^:]{1,30}:\s*"#, with: "")
        value = value.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        // Strip stray unmatched quotes left behind when trimming trailing punctuation (e.g. "Dominio 'example.com'").
        for (open, close) in [("'", "'"), ("\"", "\""), ("‘", "’"), ("“", "”")] {
            let opens = value.filter { String($0) == open }.count
            let closes = value.filter { String($0) == close }.count
            if (open == close && opens % 2 == 1) || (open != close && opens != closes) {
                let openEsc = NSRegularExpression.escapedPattern(for: open)
                let closeEsc = NSRegularExpression.escapedPattern(for: close)
                value = value.replacingRegex(#"(?<=\s)"# + openEsc + #"|"# + closeEsc + #"(?=\s)"#, with: "")
            }
        }
        let generic: Set<String> = [
            "subscription", "subscriptions", "abonnement", "abbonamento", "suscripcion", "assinatura", "abo", "lidmaatschap", "membership",
            "mitgliedschaft", "adhesion", "iscrizione", "tessera", "card", "carta", "carte", "karte", "tarjeta", "kaart", "cartao",
            "socio", "member", "membre", "mitglied", "lid", "plan", "piano", "forfait", "tarif", "tariff", "tarifa", "plano", "contract",
            "contratto", "contrat", "vertrag", "contrato", "policy", "polizza", "police", "poliza", "apolice", "polis", "insurance",
            "assicurazione", "versicherung", "seguro", "verzekering", "assurance", "account", "conto", "compte", "konto", "cuenta", "conta",
            "service", "servizio", "dienst", "servicio", "servico", "auto", "car", "casa", "home", "solo", "only", "just", "nur",
            "seulement", "apenas", "slechts", "new", "nuovo", "nuova", "nouveau", "nouvelle", "neu", "neue", "neuer", "nuevo", "nueva",
            "nieuw", "nieuwe", "novo", "nova", "your", "tuo", "tua", "il", "la", "le", "votre", "ton", "dein", "deine", "ihr", "ihre", "tu",
            "je", "uw", "seu", "sua", "the", "der", "die", "das", "el", "de", "het", "o", "a", "di", "del", "della", "monthly", "mensile",
            "mensuel", "monatlich", "mensual", "maandelijks", "mensal", "annual", "yearly", "annuale", "annuel", "jahrlich", "anual",
            "jaarlijks", "renewal", "rinnovo", "renouvellement", "verlangerung", "renovacion", "verlenging", "renovacao", "order",
            "ordine", "commande", "bestellung", "pedido", "bestelling", "encomenda", "payment", "pagamento", "paiement", "zahlung",
            "pago", "betaling", "premium", "standard", "base", "basic"
        ]
        let words = fold(value).components(separatedBy: CharacterSet.letters.union(.decimalDigits).inverted).filter { !$0.isEmpty }
        // A tier name ("Premium", "Basic Plan") is still a product; a phrase of nothing but generic words is not.
        let tiers: Set<String> = ["premium", "standard", "base", "basic"]
        guard !words.isEmpty, value.count >= 2, value.count <= 60,
              words.contains(where: { !generic.contains($0) || tiers.contains($0) }) else { return nil }
        return value
    }

    static func subjectKind(_ subject: String) -> MailEvidence.Kind? {
        let folded = fold(subject)
        return cueKinds.first { folded.regexRange($0.pattern) != nil }?.kind
    }

    /// A status the subject states in the past tense, in any supported language. A subject is short
    /// and reliable on these, while the model tends to read any price in the body as a payment.
    static func subjectStatus(_ subject: String) -> MailEvidence.Kind? {
        let statuses: [(MailEvidence.Kind, String)] = [
            (.refund, #"\b(?:refund\w*|rimbors\w*|rembours\w*|erstattung|ruckerstattung|reembolso\w*|terugbetaling|reembolso|estorno)\b"#),
            (.paymentFailed, #"\b(?:payment (?:failed|declined)|didn.t go through|(?:pagamento|addebito) non (?:e )?(?:stato )?(?:andato a buon fine|riuscito)|paiement a echoue|(?:couldn.t|could not|were unable to|weren.t able to) (?:charge|collect|process)|non (?:siamo riusciti|e stato possibile) (?:a |ad )?(?:addebitare|incassare)|n.avons pas pu (?:prelever|debiter|encaisser)|konnten\b.{0,40}\bnicht (?:abbuchen|einziehen|belasten)|no (?:hemos )?(?:podido|pudimos) (?:cobrar|cargar|procesar)|konden\b.{0,40}\bniet (?:afschrijven|innen|incasseren)|nao conseguimos cobrar|pagamento (?:non riuscito|rifiutato)|paiement (?:refuse|echoue|a echoue)|zahlung (?:fehlgeschlagen|abgelehnt)|pago (?:rechazado|fallido)|betaling (?:is )?mislukt|nao conseguimos processar|pagamento recusado)\b"#),
            (.cancelled, #"\b(?:has been cancell?ed|was cancell?ed|is cancell?ed|e stato annullat\w|e stata annullat\w|annullat[oa]|disdett[oa]|a ete resilie\w*|resilie\w*|annule\w*|gekundigt|kundigung (?:wurde )?bestatigt|storniert|stornat[oa]|cancelad[oa]|has cancelado|is opgezegd|opgezegd|geannuleerd|foi cancelad[oa])\b"#),
            (.ended, #"\b(?:has expired|expired|has ended|e scadut[oa]|scadut[oa]|a expire|expiree?|ist abgelaufen|abgelaufen|ha caducado|caducad[oa]|ha expirado|is verlopen|verlopen|expirou)\b"#)
        ]
        let folded = fold(subject)
        // An expired or cancelled card is a payment problem, not the end of a subscription.
        let card = #"\b(?:card|carta|carte|karte|tarjeta|kaart|cartao|payment method|metodo di pagamento|moyen de paiement|zahlungsmethode|metodo de pago|betaalmethode|forma de pagamento)\b"#
        let found = statuses.first { folded.regexRange($0.1) != nil }?.0
        if found != .paymentFailed, folded.regexRange(card) != nil { return nil }
        return found
    }

    /// A bill that states money to pay and does not confirm a payment.
    static func statesDuePayment(_ text: String) -> Bool {
        let text = withoutPastTerm(text)
        let due = #"\b(?:da pagare|scadenza|sara addebitat\w*|verra addebitat\w*|addebito .{0,40}\bil \d{1,2}[/.-]\d{1,2}|amount due|total due|balance due|payment due|due date|due on|we.ll collect|we will collect|to be paid|will be (?:charged|debited|collected)|a payer|sera prelevee?|date limite|zahlbar|fallig|zu zahlen|wird .{0,60}(?:abgebucht|eingezogen|belastet)|abbuchung erfolgt|a pagar|se cargara|fecha de cargo|fecha limite|vencimiento|te betalen|wordt .{0,60}afgeschreven|schrijven .{0,60}\baf\b|vervaldatum|valor a pagar|data limite|sera debitad[oa]|vencimento)\b"#
        let paid = #"\b(?:paid|pagat[oa]|paye|bezahlt|pagad[oa]|betaald|pago com|pago con|valor pago|recebemos|ricevuto|received|nous avons recu|zahlung (?:ist )?(?:eingegangen|erhalten)|hemos recibido|ontvangen|confirm\w*|bestatig\w*|grazie per il pagamento|thank you for your payment|thanks for your payment|merci pour votre paiement|vielen dank fur ihre zahlung|gracias por tu pago|bedankt voor je betaling|obrigado pelo (?:seu )?pagamento|zahlungsdatum|charged)\b"#
        let folded = fold(text)
        return folded.regexRange(due) != nil && folded.regexRange(paid) == nil
    }

    /// A subject that calls the message a receipt: money already moved.
    static func isReceiptSubject(_ subject: String) -> Bool {
        let receipt = #"\b(?:receipt|ricevuta|recu|quittung|zahlungsbeleg|recibo|ontvangstbewijs|betaalbewijs|comprovante)\b"#
        return fold(subject).regexRange(receipt) != nil
    }

    /// A subject that announces a membership or trial has begun.
    static func announcesStart(_ subject: String) -> Bool {
        let start = #"\b(?:welcome|benvenut\w*|bienvenue|willkommen|bienvenid\w*|welkom|bem-vind\w*)\b|\b(?:trial|prova|essai|probe\w*|prueba|proef\w*|teste)\b.{0,40}\b(?:started|begun|begins|starts|iniziat\w*|comincia\w*|commence|a commence|begonnen|beginnt|comenzado|empezado|comienza|gestart|begonnen|comecou|iniciad\w*)\b"#
        return fold(subject).regexRange(start) != nil
    }

    /// A subject that dates a start in the future: "starts in 3 days", "inizia tra 3 giorni".
    static func announcesFutureStart(_ subject: String) -> Bool {
        let future = #"\b(?:starts?|begins?|renews?|startet|beginnt|inizia|parte|commence|demarre|comienza|empieza|begint|start|comeca|inicia)\b.{0,30}\b(?:in|tra|fra|dans|en|em|over)\s+(?:\d+|one|two|three|un|uno|due|tre|deux|trois|zwei|drei|dos|tres|twee|drie|dois)\s+(?:days?|tagen?|giorni|jours|dias|dagen)\b"#
        return fold(subject).regexRange(future) != nil
    }

    /// A warning that a subscription will run out unless renewed by hand, with no automatic payment stated.
    static func warnsOfExpiry(_ text: String) -> Bool {
        let expiry = #"\b(?:will expire|expires (?:on|in|soon)|is expiring|about to expire|scadra|sta per scadere|in scadenza|expirera|va expirer|arrive a (?:expiration|echeance)|lauft .{0,30}\bab\b|endet bald|caducara|vencera|va a caducar|verloopt|loopt .{0,30}\baf\b|vai expirar|expira em)\b"#
        let renewByHand = #"\b(?:renew now|renew today|rinnova(?:lo|la)? ora|rinnova subito|renouvel(?:ez|er) (?:des maintenant|maintenant)|jetzt verlangern|renueva (?:ahora|ya)|verleng nu|nu verlengen|renove (?:agora|ja))\b"#
        let automatic = #"\b(?:automatic\w*|auto-renew\w*|automaticamente|automatique\w*|automatisch\w*|automaticamente|will be (?:charged|debited)|sara addebitat\w*|verra addebitat\w*|sera preleve\w*|wird .{0,60}abgebucht|se cargara|wordt .{0,60}afgeschreven|sera debitad\w*)\b"#
        let folded = fold(text)
        return folded.regexRange(expiry) != nil && folded.regexRange(renewByHand) != nil &&
            folded.regexRange(automatic) == nil
    }

    /// Subjects that announce a promotion or a terms change, in any supported language.
    static func isNoticeSubject(_ subject: String) -> Bool {
        let notice = #"\d+ ?%|black friday|cyber monday|\b(?:save|risparmia|economisez|spare|sparen|ahorra|bespaar|poupe)\b|\b(?:terms|t&cs?|condizioni|termini|conditions|cgu|cgv|agb|bedingungen|condiciones|voorwaarden|termos|privacy|datenschutz|privacidad|privacidade|confidentialite|fee (?:updates?|changes?|schedule)|updates? to (?:our )?fees|commission-free|wholesale price)\b"#
        return fold(subject).regexRange(notice) != nil
    }

    /// Subjects announcing general legal terms, T&Cs, fee schedules, or wholesale registry pricing
    /// rather than a personal subscription price change.
    static func isGeneralTermsOrFeeNotice(_ subject: String) -> Bool {
        let terms = #"\b(?:terms(?: and conditions| of (?:service|use))?|t&cs?|condizioni generali|termini (?:di servizio|e condizioni)|conditions generales|cgu|cgv|agb|geschaftsbedingungen|nutzungsbedingungen|condiciones generales|terminos y condiciones|algemene voorwaarden|termos (?:e condicoes|de uso|de servico)|privacy|datenschutz|privacidad|privacidade|confidentialite|fee (?:updates?|changes?|schedule)|updates? to (?:our )?fees|commission-free|wholesale price)\b"#
        return fold(subject).regexRange(terms) != nil
    }

    static func related(_ lhs: String, _ rhs: String) -> Bool {
        lhs.count >= 3 && rhs.count >= 3 && (lhs.contains(rhs) || rhs.contains(lhs))
    }

    static func occurrenceLine(_ money: Money, _ occurrences: [Occurrence]) -> Int? {
        occurrences.first { $0.money.value == money.value }?.line
    }

    /// Words that make a price a first-period, trial or promotional one, all languages folded.
    static let introductoryCue = #"\b(?:first(?! (?:payment|charge|bill|invoice|instal))|intro\w*|trial|promo\w*|special offer|welcome offer|discount\w*|prim[aoei](?! (?:pagament|addebit|fattur|rata|bollett))|premi(?:ere?|ers?)s?(?! (?:paiement|prelevement|facture))|erste[nr]?(?! (?:zahlung|abbuchung|rechnung|rate))|primer[oa]?(?! (?:pago|cargo|cobro|factura|cuota))|primeir[oa]s?(?! (?:pagamento|cobranca|fatura|mensalidade))|eerste(?! (?:betaling|afschrijving|factuur))|prova|essai|probe\w*|prueba|proef\w*|teste|gratis|gratuit\w*|kostenlos|scont\w*|offerta di benvenuto|offre de bienvenue|remise|reduction|rabatt\w*|angebot|willkommensangebot|descuento|oferta|korting|aanbieding|desconto)\b"#

    /// An amount the text presents as a first-period, trial or promotional price.
    /// The last cell of a table row's text before an amount: "… | basic première période de 4 semaines: | ".
    /// The words given with an amount: its table cell, or in running text its clause.
    static func ownCell(_ occurrence: Occurrence) -> String {
        occurrence.alone || occurrence.label.contains("|") || occurrence.label.contains("\t") ? lastCell(of: occurrence.label) : occurrence.clause
    }

    static func lastCell(of label: String) -> String {
        label.components(separatedBy: CharacterSet(charactersIn: "|\t")).map { $0.trimmingCharacters(in: .whitespaces) }
            .last { !$0.isEmpty } ?? ""
    }

    /// A first-period, trial or promotional price, from the words given with it.
    static func statesIntroductory(_ text: String) -> Bool {
        if firstPeriodCycle(text) != nil { return true }
        let period = #"\b(?:first|primo|prima|premiere|erste\w*|primer\w*|primeir\w*|eerste)\s+(?:period\w*|periode|zeitraum|\d+\s+(?:weeks?|settimane|semaines|wochen|semanas|weken|months?|mesi|mois|monate?|meses|maanden|days?|giorni|jours|tage|dias|dagen))\b"#
        return fold(text).regexRange(period) != nil
    }

    static func isIntroductory(_ occurrence: Occurrence) -> Bool {
        // "After the free trial, €12.99 a month": the trial words describe what comes before this price.
        let after = #"\b(?:after|once|when|at the end of|nach|sobald|wenn|am ende|dopo|al termine d\w*|alla fine d\w*|terminat[oa]|finit[oa]|apres|une fois|a la fin d\w*|lorsque|despues d\w*|tras|al (?:terminar|finalizar)|cuando|na|na afloop van|zodra|als|depois d\w*|apos|ao fim d\w*|quando|terminad[oa])\b[^,;]{0,40}\b(?:trial|first|intro\w*|promo\w*|offer|free|prim\w*|premi\w*|erste\w*|eerste|prova|essai|probe\w*|test\w*|prueba|proef\w*|teste|gratis|gratuit\w*|kostenlos\w*|period\w*|periode|zeitraum|monat|mese|mois|mes|maand|month|weeks?|settimane|semaines|wochen|semanas|weken)\b"#
        let clause = fold(occurrence.clause).replacingRegex(after, with: " ")
        return clause.regexRange(introductoryCue) != nil
    }

    /// An amount stated with its period and not presented as an introductory one.
    static func regular(_ occurrence: Occurrence) -> Bool {
        // The period may sit in another clause of a line that prices one thing ("€29.90, billed monthly").
        !cycleCues(in: occurrence.alone ? occurrence.label : occurrence.clause).isEmpty && !isIntroductory(occurrence) &&
            !statesIntroductory(ownCell(occurrence))
    }

    static func regularPrice(occurrences: [Occurrence], document: Document) -> Money? {
        let regulars = occurrences.filter { $0.money.hasMarker && $0.money.value > 0 && regular($0) }
        guard let first = regulars.first, Set(regulars.map(\.money.value)).count == 1 else { return nil }
        var money = first.money
        money.currency = resolveCurrency(money.currency, stated: nil, document: document, occurrences: occurrences)
        return money
    }

    struct Money: Equatable, Sendable {
        var value: Decimal
        var currency: String?
        var hasDecimals = true
        var hasMarker = true
    }

    struct Occurrence {
        let money: Money
        let line: Int
        /// The words that label this amount: its line, or in a line of several amounts (a flattened
        /// table) the text since the previous amount.
        let label: String
        /// The clause of the line that holds this amount: "€1 for the first month, then €9.99/month"
        /// gives "€1 for the first month" and "€9.99/month".
        let clause: String
        /// The only priced amount on its line.
        let alone: Bool
        /// The folded text between the previous priced amount (or the line start) and this one.
        var before: String = ""
    }

    /// Where one clause about a price ends and the next begins, folded text.
    static let clauseBreak = #"[,;]|\.\s|\b(?:after|then|thereafter|dopo|poi|apres|ensuite|puis|danach|anschliessend|despues|luego|daarna|depois|apos)\b"#

    static func occurrences(in lines: [String]) -> [Occurrence] {
        lines.indices.flatMap { index -> [Occurrence] in
            let line = lines[index]
            let tokens = rangedMoney(in: line, allowBare: false)
            let single = tokens.filter(\.money.hasMarker).count <= 1
            var previous = line.startIndex
            return tokens.enumerated().map { offset, token in
                let start = min(previous, token.range.lowerBound)
                if token.money.hasMarker { previous = token.range.upperBound }
                let end = tokens.dropFirst(offset + 1).first(where: \.money.hasMarker)?.range.lowerBound ?? line.endIndex
                let before = fold(String(line[start..<token.range.lowerBound]))
                let after = fold(String(line[token.range.upperBound..<max(token.range.upperBound, end)]))
                let lead = rangedMatches(clauseBreak, in: before).last.map { String(before[$0.range.upperBound...]) } ?? before
                let tail = rangedMatches(clauseBreak, in: after).first.map { String(after[..<$0.range.lowerBound]) } ?? after
                // A table rendered one cell per line: "TOTAL:" above "9.99 €" labels it.
                let bare = single && line.replacingOccurrences(of: String(line[token.range]), with: "").regexRange(#"\p{L}"#) == nil
                // "… renews on 12 January for €79.00. Your 20% loyalty discount is included.": a later sentence of the same line
                // does not label this amount.
                let sentenceEnd = line[token.range.upperBound...].regexRange(#"[.!?](?=\s+\p{Lu})"#)?.lowerBound ?? line.endIndex
                let label = bare && index > 0 ? lines[index - 1] + " " + line : (single ? String(line[..<sentenceEnd]) : String(line[start..<token.range.lowerBound]))
                return Occurrence(money: token.money, line: index, label: label,
                                  clause: lead + " " + fold(String(line[token.range])) + " " + tail, alone: single, before: before)
            }
        }
    }

    static func verifiedAmount(_ event: RawEvent, kind: MailEvidence.Kind, occurrences: [Occurrence],
                                       document: Document, allowTotal: Bool) -> Money? {
        let payable = kind == .charge || kind == .upcomingCharge || kind == .refund
        let total = occurrences.filter { $0.money.hasMarker && isTotalLine($0.label) && !isSecondaryLine($0.label) }
        let totals = Set(total.map { $0.money.value })
        func settle(_ occurrence: Occurrence) -> Money {
            var money = occurrence.money
            money.currency = resolveCurrency(money.currency, stated: event.currency, document: document, occurrences: occurrences)
            return money
        }
        // "2 × 196,30 €": the priced token, not the count before it.
        let proposed = event.amount.map { rangedMoney(in: $0, allowBare: true, keepUnits: true).map(\.money) } ?? []
        guard let printed = proposed.first(where: \.hasMarker) ?? proposed.first, printed.value > 0 else {
            // A single labelled total is what a one-event receipt or bill charges.
            guard payable, allowTotal, totals.count == 1, let only = total.first else { return nil }
            return settle(only)
        }
        let matching = occurrences.filter { occurrence in
            guard occurrence.money.value == printed.value else { return false }
            if !compatible(occurrence.money.currency, printed.currency) { return false }
            let label = occurrence.label
            // "Carte de remplacement 20,00" in a payment confirmation: the only amount of a paid mail, even without a sign.
            let onlyAmount = kind == .charge && occurrence.money.hasDecimals && Set(occurrences.map(\.money.value)).count == 1 &&
                statesPaid(document.subject + "\n" + document.text)
            return occurrence.money.hasMarker || (occurrence.money.hasDecimals && (isTotalLine(label) || hasClue(label))) || onlyAmount
        }
        guard !matching.isEmpty else {
            // The model read a unit rate ("3 hours × €1.50") or joined digits that are printed nowhere
            // ("78 000,02" from two cells): the order's single labelled total is what was charged.
            let raw = event.amount ?? ""
            let joined = raw.regexRange(#"\d[\s\x{00A0}\x{202F}]+\d"#) != nil &&
                compact(document.text).contains(raw.filter(\.isNumber))
            // An instalment offer ("oppure 12 rate da 38,31 €/mese") read as the payment: the paid total.
            let instalment = document.allOccurrences.contains {
                $0.money.value == printed.value && isInstalment(document.lines[$0.line]) && !statesPaid(document.lines[$0.line])
            }
            guard payable, allowTotal, totals.count == 1, let only = total.first,
                  unitRates(in: document).contains(printed.value) || joined || instalment else { return nil }
            return settle(only)
        }
        if payable, matching.allSatisfy({ isSecondaryLine($0.label) }) {
            // Tax, subtotal or balance reported in place of the printed total.
            guard totals.count == 1, let only = total.first else { return nil }
            return settle(only)
        }
        let chosen = matching.first { !isSecondaryLine($0.label) } ?? matching[0]
        if kind == .charge || kind == .upcomingCharge || kind == .started, allowTotal, totals.count == 1, let only = total.first,
           !matching.contains(where: { isTotalLine($0.label) }), only.money.value > chosen.money.value,
           kind != .started || isTotalLine(document.lines[only.line]) && statesPaidTotal(document) {
            // A line item reported in place of the order's printed total.
            return settle(only)
        }
        if kind == .priceChange || kind == .upcomingCharge, let current = newPrice(on: chosen.line, occurrences: occurrences) {
            return settle(current)
        }
        return settle(chosen)
    }

    /// On a line that prints an old and a new price ("from X to Y", "Y instead of X"), the new one.
    static func newPrice(on line: Int, occurrences: [Occurrence]) -> Occurrence? {
        let prices = occurrences.filter { $0.line == line && $0.money.hasMarker }
        guard Set(prices.map(\.money.value)).count == 2 else { return nil }
        let old = #"(?:statt(?: bisher)?|bisher|instead of|invece di|anziche|au lieu de|en lugar de|en vez de|in plaats van|em vez de|da|from|de|von|van|previously|precedentemente|avant)\s*:?\s*$"#
        let current = prices.filter { fold($0.label).regexRange(old) == nil }
        guard current.count == 1, current.count < prices.count else { return nil }
        return current[0]
    }

    static func resolveCurrency(_ marker: String?, stated: String?, document: Document, occurrences: [Occurrence]) -> String? {
        let statedCode = stated.map { $0.trimmingCharacters(in: .whitespaces).uppercased() }.flatMap { code in
            Locale.commonISOCurrencyCodes.contains(code) ? code : nil
        }
        let dollars: Set<String> = ["USD", "CAD", "AUD", "NZD", "HKD", "SGD", "MXN", "TWD"]
        let documentCodes = Set(occurrences.compactMap { canonical($0.money.currency) }.filter { $0 != "$" && $0 != "KR" })
        switch canonical(marker) {
        case "$"?:
            if let statedCode, dollars.contains(statedCode) { return statedCode }
            let printed = documentCodes.intersection(dollars)
            return printed.count == 1 ? printed.first : "USD"
        case "KR"?:
            let byLanguage = ["sv": "SEK", "nb": "NOK", "no": "NOK", "da": "DKK"][document.language]
            return byLanguage ?? (["SEK", "NOK", "DKK"].contains(statedCode ?? "") ? statedCode : nil)
        case let code?:
            return code
        case nil:
            if let statedCode, documentCodes.isEmpty || documentCodes.contains(statedCode) { return statedCode }
            return documentCodes.count == 1 ? documentCodes.first : nil
        }
    }

    static func compatible(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let a = canonical(lhs), let b = canonical(rhs), a != b else { return true }
        let families: [Set<String>] = [["$", "USD", "CAD", "AUD", "NZD", "HKD", "SGD", "MXN", "TWD"], ["KR", "SEK", "NOK", "DKK"]]
        return families.contains { $0.contains(a) && $0.contains(b) && (a == "$" || b == "$" || a == "KR" || b == "KR") }
    }

    static func canonical(_ marker: String?) -> String? {
        guard let marker = marker?.trimmingCharacters(in: .whitespaces), !marker.isEmpty else { return nil }
        let symbols = ["€": "EUR", "£": "GBP", "¥": "JPY", "₹": "INR", "US$": "USD", "CA$": "CAD", "C$": "CAD", "AU$": "AUD",
                       "A$": "AUD", "NZ$": "NZD", "HK$": "HKD", "S$": "SGD", "R$": "BRL", "FR.": "CHF", "ZŁ": "PLN",
                       "EURO": "EUR", "EUROS": "EUR", "KR.": "KR"]
        let upper = marker.uppercased()
        return symbols[upper] ?? symbols[marker] ?? upper
    }

}
