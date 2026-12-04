import Foundation
import OboloCore

extension MailExtraction {
    // MARK: - What the message is about

    /// Subscription, membership, plan or contract wording, in any supported language.
    static let subscriptionNoun = #"\b(?:subscri\w*|abonn\w*|abbonam\w*|suscrip\w*|assinatur\w*|lidmaatschap\w*|mitgliedschaft\w*|membership\w*|tessera|plan|plans|piano|forfait|abo|contract\w*|contratt\w*|contrat|vertrag\w*|contrato\w*|adhesion|iscrizione|socio|tarif|tariff|tarifa|tariffa|tarief|trial|free trial|prova gratuita|periodo di prova|essai|probe\w*|prueba|proef\w*|periodo de teste)\b"#
    /// The reader subscribed or joined: a subscription in itself.
    static let subscribedVerb = #"\b(?:(?:you(?:'ve| have)? |you're now |now )?(?:subscribed|signed up for|joined)|abbonat[oa]|iscritt[oa]|abonne\w*|inscrit\w*|abonniert|angemeldet|suscrit[oa]|te has (?:suscrito|unido)|geabonneerd|lid geworden|assinou|inscreveu)\b"#
    /// Recurring terms: renewal, automatic or recurring billing.
    static let recurringTerm = #"\b(?:renew\w*|recurring|auto-?renew\w*|rinnov\w*|ricorrent\w*|renouvel\w*|recurrent\w*|verlanger\w*|wiederkehrend\w*|renova\w*|recurrente|verleng\w*|terugkerend\w*|recorrente|automatic\w*|automatica\w*|automatique\w*|automatisch\w*|until (?:you )?cancel\w*|fino a disdetta|jusqu'a resiliation|bis (?:zur )?kundigung|hasta que (?:la )?cancel\w*|tot (?:je )?opzeg\w*|ate cancelar|cancel (?:at )?any ?time|disd(?:ire|ici) (?:quando vuoi|in qualsiasi momento)|resiliable a tout moment|jederzeit kundbar|jederzeit kundigen|(?:puedes )?cancela\w* cuando quieras|(?:altijd|maandelijks) opzegbaar|altijd opzeggen|cancel\w* a qualquer momento)\b"#

    /// Lines that are not boilerplate, folded.
    static func statements(_ document: Document) -> [String] {
        [document.foldedSubject] + document.foldedLines.indices.compactMap { document.footerIndices.contains($0) ? nil : document.foldedLines[$0] }
    }

    /// Subscription, membership, plan or contract wording together with recurring terms.
    static func statesSubscription(_ document: Document) -> Bool {
        let text = statements(document).joined(separator: "\n")
        if text.regexRange(subscribedVerb) != nil { return true }
        let cycles = !cycleCues(in: billingText(document)).isEmpty
        // "Si rinnova il 1 apr 2026 (mensile)": a renewal on a period is a subscription however it is named.
        if cycles, text.regexRange(#"\b(?:renew\w*|rinnov\w*|renouvel\w*|verlanger\w*|renova\w*|verleng\w*|auto-?renew\w*)\b"#) != nil { return true }
        return text.regexRange(subscriptionNoun) != nil &&
            (text.regexRange(recurringTerm) != nil || !cycleCues(in: billingText(document)).isEmpty)
    }

    /// Money that goes to the reader: salary, severance or an incentive to leave, a payout, cashback,
    /// a reimbursement of expenses or the proceeds of a sale.
    static func paysTheReader(_ document: Document) -> Bool {
        let incoming = #"\b(?:payroll|payslip|pay slip|salary|wages?|severance|redundancy pay|payout|pay-out|cashback|cash back|expense (?:claim|reimbursement)|reimburse\w*|sale proceeds|proceeds of (?:the|your) sale|busta paga|cedolino|stipendio|retribuzione|tfr|incentiv\w* all'esodo|risoluzione consensuale|buonuscita|nota spese|rimborso (?:delle )?spese|bulletin de (?:paie|salaire)|salaire|indemnite de (?:rupture|licenciement|depart)|rupture conventionnelle|note de frais|gehaltsabrechnung|lohnabrechnung|gehalt|abfindung|auszahlung|aufhebungsvertrag|spesenabrechnung|nomina|salario|finiquito|indemnizacion|reembolso de gastos|loonstrook|salaris|ontslagvergoeding|vaststellingsovereenkomst|uitbetaling|onkostenvergoeding|holerite|rescisao|indenizacao|reembolso de despesas|(?:we(?:'ve| have)|we will) (?:pay|paid|transfer\w*|sen[dt]) you|(?:verra|sara) (?:corrisposto|corrisposta|accreditat\w*|versat\w*) (?:a te|a lei|al dipendente|sul tuo conto)|vous sera (?:verse|vire)e?|wird ihnen .{0,30}uberwiesen|se te (?:abonara|ingresara)|wordt .{0,30}aan je (?:uitbetaald|overgemaakt)|sera (?:pago|depositado) (?:a voce|na sua conta))\b"#
        let text = statements(document).joined(separator: "\n")
        if text.regexRange(incoming) != nil { return true }
        // Direction, whatever the noun: the sender moved money to the reader ("nous vous avons versé",
        // "your transfer is on its way to your bank account"). A refund has its own kind.
        let toReader = #"\b(?:we(?:'ve| have)? (?:just )?(?:paid|sent|transferred|credited|deposited|wired|issued) (?:you\b|to you|to your)|(?:vous|t') ?avons (?:bien )?(?:verse|vire|credite|transfere|paye|envoye)|(?:ti|le|vi) abbiamo (?:appena )?(?:accreditato|versato|bonificato|pagato|trasferito|inviato)|wir haben (?:ihnen|dir|euch)\b.{0,60}\b(?:uberwiesen|ausgezahlt|ausbezahlt|gutgeschrieben)|(?:te|le|os) hemos (?:pagado|abonado|transferido|ingresado|enviado)|we hebben\b.{0,50}\baan (?:je|jou|u)\b.{0,10}(?:uitbetaald|overgemaakt|betaald)|we hebben (?:je|u)\b.{0,40}\b(?:uitbetaald|overgemaakt)|(?:creditamos|transferimos|pagamos|depositamos)\b.{0,40}\b(?:para si|para voce|na sua conta|a voce|para a sua conta|em sua conta)|(?:transfer\w*|credit\w*|deposit\w*|accreditat\w*|bonificat\w*|versat\w*|verse\w*|vire\w*|uberwiesen|gutgeschrieben|ausgezahlt|transferid\w*|ingresad\w*|abonad\w*|overgemaakt|uitbetaald|bijgeschreven|transferimos|creditamos|depositamos)\b[^.\n]{0,60}\b(?:(?:to|on|into) your (?:bank )?account|sul tuo conto|sur votre compte|auf (?:ihr|dein)\w* konto|en tu cuenta|naar (?:je|uw) rekening|op (?:je|uw) rekening|para a sua conta|na sua conta|em sua conta)|(?:transfer|payout|virement|bonifico|uberweisung|auszahlung|transferencia|overboeking|uitbetaling|transferencia)\b.{0,40}\b(?:is on (?:its|the) way|on its way|est en route|en route|e in arrivo|in arrivo|ist unterwegs|unterwegs|esta en camino|va en camino|is onderweg|onderweg|esta a caminho|a caminho)|(?:arrive\w*|reach|raggiunger\w*|sara visibile|arrivera|ankommen|eintreffen|gutgeschrieben|llegara|aparecera|bijgeschreven|chegara|creditad[oa])\b.{0,40}\b(?:(?:sur )?votre compte|your (?:bank )?account|tuo conto|(?:ihr|dein)\w* konto|tu cuenta|je rekening|uw rekening|sua conta))"#
        let refund = #"\b(?:refund\w*|rimbors\w*|rembours\w*|erstatt\w*|reembols\w*|terugbetal\w*|estorn\w*|devolu\w*)\b"#
        guard text.regexRange(refund) == nil else { return false }
        if text.regexRange(toReader) != nil { return true }
        // "Hemos transferido 63,20 € a tu cuenta", "we've paid out $48.75 for your earnings": the sender, in the first
        // person plural, moved an amount to the reader's account or for the reader's sales.
        let sender = #"\b(?:we(?:'ve| have)?|hemos|abbiamo|nous (?:vous |t')?avons|wir haben|we hebben|(?:transferimos|creditamos|depositamos|enviamos|pagamos))\b"#
        let moved = #"\b(?:sent|paid out|paid|transferred|wired|deposited|credited|released|transferido|enviado|abonado|ingresado|depositado|accreditato|inviato|bonificato|versato|trasferito|vire|verse|envoye|transfere|credite|uberwiesen|ausgezahlt|ausbezahlt|gutgeschrieben|overgemaakt|uitbetaald|gestort|bijgeschreven|transferimos|creditamos|depositamos|enviamos)\b"#
        let destination = #"\b(?:(?:to|into|on) your (?:bank |paypal )?account|(?:a|en) (?:tu|su) cuenta|sul (?:tuo|suo) conto|(?:sur|vers) (?:votre|ton) compte|auf (?:ihr|dein)\w* (?:bank)?konto|(?:naar|op) (?:je|uw|jouw) (?:bank)?rekening|(?:para|na|em) (?:a )?sua conta)\b"#
        let purpose = #"\b(?:for your (?:\w+ )?(?:sales|earnings|payouts?|commissions?)|por (?:tus|sus) (?:ventas|ganancias)|per (?:le tue|le sue) vendite|per i (?:tuoi|suoi) guadagni|pour (?:vos|tes) (?:ventes|gains)|fur (?:deine|ihre) (?:verkaufe|einnahmen)|voor (?:je|uw) (?:verkopen|inkomsten)|pel[ao]s (?:suas|seus) (?:vendas|ganhos))\b"#
        return statements(document).contains { line in
            guard let start = line.regexRange(sender),
                  let verb = line.regexRange(moved, range: start.upperBound..<line.endIndex),
                  line.distance(from: start.upperBound, to: verb.lowerBound) <= 60, !moneyTokens(in: line).isEmpty else { return false }
            return line.regexRange(destination) != nil || line.regexRange(purpose) != nil
        }
    }

    /// "Your Example Subscription is ready", "Il tuo abbonamento è attivo", "You've successfully subscribed to …".
    static func announcesReadySubscription(_ text: String) -> Bool {
        let ready = #"\b(?:subscription|membership|plan) (?:is|is now) (?:ready|active|activated|live)|successfully (?:subscribed|signed up|joined)|abbonamento (?:e|e ora|e stato) (?:attiv[oa]|attivat[oa]|pronto)|iscrizione (?:e|e stata) (?:attiva|confermata)|abonnement (?:est|est desormais) (?:actif|active|pret)|(?:abo|abonnement|mitgliedschaft) ist (?:jetzt )?(?:aktiv|bereit|freigeschaltet)|(?:suscripcion|membresia) (?:esta|ya esta) (?:activa|lista)|(?:abonnement|lidmaatschap) is (?:nu )?(?:actief|geactiveerd)|(?:assinatura|subscricao) (?:esta|foi) (?:ativa|ativada|pronta)|(?:you(?:'ve| have)|you're now|you are now) (?:successfully )?(?:subscribed|signed up)|te has (?:suscrito|dado de alta)|(?:suscripcion|membresia) (?:ha sido|se ha) activad[ao]|ti sei (?:abbonat[oa]|iscritt[oa])|abbonamento (?:e stato )?attivat[oa]|(?:vous etes|tu es) (?:desormais |bien )?abonne\w*|abonnement (?:a ete|est) (?:active|activee)|(?:sie haben|du hast)\b.{0,50}\b(?:abonniert|gebucht)|(?:abo|abonnement|mitgliedschaft) (?:ist|wurde) (?:jetzt |erfolgreich )?(?:aktiv|aktiviert|freigeschaltet)|(?:je|u) bent (?:nu )?geabonneerd|abonnement is (?:nu )?(?:actief|geactiveerd)|voce (?:assinou|subscreveu)|(?:assinatura|subscricao) (?:esta|foi) (?:ativa|ativada)|\b(?:your|tu|il tuo|votre|ihr|dein|je|uw|o seu|a sua) (?:new|nuevo|nueva|nuovo|nuova|nouvelle|nouveau|neuer|neue|neues|nieuwe|novo|nova) (?:plan|piano|formule|forfait|tarif|abo|abonnement|plano|subscription|suscripcion|abbonamento|assinatura)\b"#
        return fold(text).regexRange(ready) != nil
    }

    /// The message speaks to the reader about their own contract, account, plan or mandate,
    /// or states something the reader or the sender did to it. A guide or a digest does not.
    static func addressesReader(_ document: Document) -> Bool {
        if concernsOwnService(document) { return true }
        return speaksToReader(statements(document).joined(separator: "\n"))
    }

    /// Second-person wording about the reader's own account, contract or plan, or what the reader or the sender did to it.
    static func speaksToReader(_ text: String) -> Bool {
        let own = #"\b(?:your|tuo|tua|tuoi|vostr[oai]|suo|sua|votre|vos|ton|ta|dein\w*|ihr\w*|euer|tu|tus|su|sus|jouw|uw|je|seu|teu)[\s-]+(?:[\w']+[\s-]+){0,3}(?:account|conto|compte|konto|kundenkonto|cuenta|conta|mandate|mandato|mandat|lastschrift\w*|direct debit|domiciliacion|machtiging|trial|prova|essai|probe\w*|prueba|proefperiode|order|ordine|commande|bestellung|pedido|bestelling|refund|rimborso|remboursement|erstattung|reembolso|terugbetaling|access|accesso|acces|zugang|acceso|toegang|acesso|card|carta|carte|karte|tarjeta|kaart|cartao|license|licenza|licence|lizenz|licencia|licentie|licenca|policy|polizza|police|\w*versicherung|poliza|polis|apolice|insurance|assicurazione|assurance|seguro|\w*verzekering|cover|coverage|copertura|couverture|deckung|versicherungsschutz|cobertura|dekking|cancellation|disdetta|annullamento|recesso|resiliation|kundigung|cancelacion|baja|opzegging|cancelamento|iscrizione|adesione|tessera|adhesion|inscription|abonnement|anmeldung|inscripcion|suscripcion|inschrijving|inscricao|assinatura|abo|membership|mitgliedschaft|lidmaatschap|subscription|abbonamento)\b"#
        let acted = #"\b(?:you(?:'ve| have)?|we(?:'ve| have)|hai|ha|abbiamo|vous avez|tu as|nous avons|sie haben|du hast|wir haben|has|usted ha|hemos|je hebt|u heeft|we hebben|voce|nos)\s+(?:\w+\s+){0,2}(?:cancel\w*|annullat\w*|disdett\w*|disdic\w*|resilie\w*|annule\w*|gekundigt|storniert|cancelad\w*|opgezegd|geannuleerd|subscrib\w*|abbonat\w*|abonne\w*|abonniert|suscrit\w*|geabonneerd|assin\w*|signed up|joined|iscritt\w*|inscrit\w*|angemeldet|authori[sz]ed|autorizzat\w*|autorise\w*|erteilt|autorizad\w*|gemachtigd|refunded|rimborsat\w*|rembourse\w*|erstattet|reembolsad\w*|terugbetaald|renewed|rinnovat\w*|renouvele\w*|verlangert|renovad\w*|verlengd|activated|attivat\w*|active\w*|aktiviert|activad\w*|geactiveerd|ativad\w*)\b"#
        let welcome = #"\b(?:welcome|benvenut[oai]|bienvenue|willkommen|bienvenid[oa]s?|welkom|bem-vind[oa]s?)\b"#
        return text.regexRange(own) != nil || text.regexRange(acted) != nil ||
            text.regexRange(welcome) != nil ||
            text.regexRange(readerSubscribedVerb) != nil
    }

    /// `subscribedVerb` without the nouns its stems also match ("abonnement", "inscription").
    static let readerSubscribedVerb = subscribedVerb.replacingOccurrences(of: "abonne\\w*", with: "abonne(?:e|es|s)?")
        .replacingOccurrences(of: "inscrit\\w*", with: "inscrit(?:e|es|s)?")

    /// What a billing kind stands on: receipt or invoice structure (a labelled total or amount due, an order, invoice,
    /// customer or contract number, a payment method, a due date, a stated payment) or a statement about the reader's
    /// own contract. A price inside a list of headlines or third-person prose has neither.
    static func hasBillingGround(_ document: Document) -> Bool {
        let occurrences = document.allOccurrences
        if occurrences.contains(where: { $0.money.hasMarker && isTotalLine($0.label) && !isSecondaryLine($0.label) }) { return true }
        if labeledReference(in: document.lines) != nil || contractReference(in: document.lines) != nil { return true }
        let structure = #"\b(?:visa|mastercard|master card|amex|american express|maestro|paypal|apple pay|google pay|iban|sepa|card ending|ending in|carta (?:che termina|terminante)|payment method|metodo di pagamento|modalita di pagamento|moyen de paiement|mode de paiement|zahlungsart|zahlungsmethode|zahlungsmittel|metodo de pago|forma de pago|betaalmethode|betaalwijze|forma de pagamento|metodo de pagamento|lastschrift\w*|direct debit|addebito diretto|domiciliazione|prelevement|domiciliacion|incasso|(?:invoice|order|customer|account|client) (?:number|no|#)|(?:numero|n\.?) (?:fattura|ordine|cliente|contratto)|codice cliente|numero de (?:facture|commande|client)|rechnungsnummer|bestellnummer|kundennummer|vertragsnummer|numero de (?:factura|pedido|cliente)|factuurnummer|bestelnummer|klantnummer|numero (?:da fatura|do pedido|de cliente))\b"#
        let text = statements(document).joined(separator: "\n")
        if text.regexRange(structure) != nil { return true }
        if statesDuePayment(text) || statesPaid(text) || isReceiptSubject(document.subject) { return true }
        let ownBill = #"\b(?:your|tuo|tua|vostr[oai]|suo|sua|votre|vos|ton|ta|dein\w*|ihr\w*|tu|tus|su|sus|jouw|uw|je|seu|teu)[\s-]+(?:[\w']+[\s-]+){0,2}(?:payment|pagamento|paiement|zahlung|pago|betaling|order|ordine|commande|bestellung|pedido|bestelling|encomenda|invoice|fattura|facture|rechnung|factura|factuur|fatura|bill|bolletta|premium|premio|prime|beitrag|cuota|premie|quota|rata)\b"#
        if text.regexRange(ownBill) != nil { return true }
        return addressesReader(document) || concernsOwnService(document)
    }

    /// "Totale addebitato", "amount charged", "montant débité", "abgebuchter Betrag", "importe cobrado": a settled total;
    /// or "renewal completed", "rinnovo completato", "erfolgreich verlängert": money already moved for a renewal.
    static let renewalThanks = #"\b(?:thanks?(?: you)? for renewing|grazie per (?:aver|avere) rinnovato|merci (?:d'avoir|pour avoir) renouvele|danke?,? (?:dass|fur die)\b.{0,80}\bverlanger\w*|gracias por renovar|bedankt voor het verlengen|obrigad[oa] por renovar|(?:has been|was|have been) renewed|(?:e|sono) stat[oaie] rinnovat[oaie]|a ete renouvele\w*|wurde\w* verlangert|(?:ha|han) sido renovad\w*|is verlengd|foi renovad\w*)\b"#

    /// "Thanks for renewing", "grazie per aver rinnovato", "wurde verlängert": one line confirming a renewal.
    static func statesSettledRenewal(line: String) -> Bool {
        fold(line).regexRange(renewalThanks) != nil
    }

    static func statesSettledRenewal(_ document: Document) -> Bool {
        let settled = #"\b(?:totale addebitato|importo addebitato|totale pagato|importo pagato|amount charged|total charged|total paid|amount paid|montant (?:debite|paye|preleve)|total (?:debite|paye)|abgebuchter betrag|bezahlter betrag|betrag (?:abgebucht|bezahlt)|gesamt bezahlt|importe (?:cobrado|cargado|pagado)|total (?:cobrado|pagado)|afgeschreven bedrag|betaald bedrag|totaal betaald|valor (?:cobrado|pago|debitado)|total (?:cobrado|pago))\b"#
        let completed = #"\b(?:renewal|renew\w*|rinnov\w*|renouvel\w*|verlanger\w*|verlangert|renovaci\w*|renovad\w*|verleng\w*|renovacao|renovad[ao])\b[^.!\n]{0,60}\b(?:completed|complete|successful|succeeded|was successful|completat[oa]|riuscit[oa]|andat[oa] a buon fine|con successo|effectue\w*|reussi\w*|erfolgreich|abgeschlossen|durchgefuhrt|completad[ao]|realizad[ao]|voltooid|gelukt|geslaagd|concluid[ao])\b|\b(?:successfully|erfolgreich|con exito|com sucesso)\b[^.!\n]{0,20}\b(?:renewed|verlangert|renovad[ao])\b"#
        let thanks = renewalThanks
        let lines = withoutPastTerm(document.lines.filter { !isFooter($0) }.joined(separator: "\n")).components(separatedBy: "\n").map(fold)
        if ([fold(document.subject)] + lines).contains(where: { $0.regexRange(thanks) != nil }) { return true }
        if lines.contains(where: { $0.regexRange(settled) != nil && !moneyTokens(in: $0).isEmpty }) { return true }
        return ([fold(document.subject)] + lines).contains { $0.regexRange(completed) != nil }
    }


    // MARK: - Round 9: issued bills and policies, enrolment documents, promotions, orders

    /// "Emissione fattura n. TF86913679", "Your invoice no. 4411 is ready", "Rechnung Nr. 88 liegt bereit": a bill the sender
    /// issued to the reader, by its number and issue wording in the subject or the opening lines.
    static func issuesBill(_ document: Document) -> Bool {
        guard document.channel == .direct else { return false }
        let number = #"\b(?:fattura|bolletta|invoice|bill|rechnung|facture|factura|factuur|fatura|nota fiscal)\s*(?:n\.?\s*[°ºo]?|nr\.?|no\.?|num(?:ero|ber|mer)?\.?|#|n\.?\s*º)\s*:?\s*[A-Z0-9][\w/.-]{2,}"#
        let issued = #"\b(?:emission[ei]|emess[ao]|emis[ea]?|e disponibile|disponibile|pronta|is (?:now )?(?:ready|available)|has been issued|issued|now available|liegt (?:fur (?:sie|dich) )?(?:bereit|vor)|ist (?:jetzt )?(?:verfugbar|online)|bereitgestellt|ausgestellt|est (?:desormais )?disponible|disponible|a ete emise|emitida|esta disponible|ya disponible|is beschikbaar|staat klaar|staat voor je klaar|uitgegeven|esta disponivel|disponivel|foi emitida)\b"#
        let opening = [document.subject] + Array(document.lines.prefix(6))
        let numbered = opening.contains { $0.regexRange(number, options: .caseInsensitive) != nil }
        return numbered && opening.map(fold).contains { $0.regexRange(issued) != nil }
    }

    /// "La tua polizza è stata emessa", "your policy has been issued", "votre contrat a été émis": the reader's policy or
    /// contract issued, which settles its purchase or renewal.
    static func statesIssuedPolicy(_ document: Document) -> Bool {
        let issued = #"\b(?:(?:tua|sua|vostra) (?:nuova )?polizza (?:e stata|e|risulta) emessa|(?:tuo|suo) contratto (?:e stato|e) emesso|your (?:new )?(?:policy|contract|insurance) (?:has been|was|is) issued|votre (?:nouvelle )?(?:police|contrat|assurance) (?:a ete|est) (?:emise?|etablie?)|(?:ihre?|deine?) (?:neue )?(?:police|versicherungspolice|versicherungsschein|vertrag)\b.{0,20}\b(?:wurde|ist) (?:ausgestellt|erstellt)|tu (?:nueva )?(?:poliza|contrato) (?:ha sido|fue|esta) emitid[oa]|(?:je|uw) (?:nieuwe )?(?:polis|contract) is (?:uitgegeven|opgemaakt|aangemaakt)|(?:a sua|o seu) (?:nova )?(?:apolice|contrato) foi emitid[oa])\b"#
        return ([document.subject] + document.lines.filter { !isFooter($0) }).contains { fold($0).regexRange(issued) != nil }
    }

    /// The subject names the reader's policy or contract with its number and a contract is attached: the documents of a
    /// new policy ("Polizza Casa & Servizi n. 39492/148/214928336/0").
    static func enrolsContract(_ document: Document) -> Bool {
        let named = #"\b(?:polizza|policy|police|versicherungs(?:schein|police|nummer)|poliza|polis|apolice|contratto|contract|contrat|vertrag|contrato)\b.{0,60}\b(?:n\.?\s*[°º]?|nr\.?|no\.?|numero|number|nummer|#)\s*:?\s*\d[\d/.-]{4,}"#
        let documentWords = #"\b(?:polizza|policy|police|versicherung|poliza|polis|apolice|contratto|contract|contrat|vertrag|contrato|premio|premium|prime|beitrag|prima|premie)\b"#
        return fold(document.subject).regexRange(named) != nil && !document.attachmentLines.isEmpty &&
            fold(document.attachmentLines.joined(separator: "\n")).regexRange(documentWords) != nil
    }

    /// A confirmation that the reader signed a subscription, membership or service contract.
    static func statesSignedContract(_ document: Document) -> Bool {
        guard !isLongDigest(document) else { return false }
        let signed = #"\b(?:(?:document\w*|contract\w*|contratt\w*|agreement|abbonament\w*|abonnement\w*|vertrag\w*|contrato\w*|overeenkomst|membership)\b.{0,35}\b(?:has been |was |is |e stato |e stata |a ete |wurde |ha sido |fue |is |foi )?(?:signed|firmat[oa]|sottoscritt[oa]|signee?|unterschrieben|unterzeichnet|firmad[oa]|ondertekend|assinad[oa])|(?:signed|firmat[oa]|signee?|unterschrieben|unterzeichnet|firmad[oa]|ondertekend|assinad[oa])\s+(?:document\w*|contract\w*|contratt\w*|agreement|abbonament\w*|abonnement\w*|vertrag\w*|contrato\w*))\b"#
        let opening = ([document.subject] + document.lines.prefix(5).filter { !isFooter($0) }).map(fold)
        guard opening.contains(where: { $0.regexRange(signed) != nil }) else { return false }
        return statesSubscription(document)
    }

    /// A late-payment penalty, surcharge or fine — not a recurring subscription charge.
    /// Checked in the subject (unconditional) and opening lines (ignoring conditional clauses like "if not paid...").
    static func isPenaltyOrFine(_ document: Document) -> Bool {
        let penalty = #"\b(?:late (?:payment )?fee|late charge|overdue fee|penalty fee|non-payment of tuition|addebito aggiuntivo|indennita di mora|interessi di mora|sanzione|multa|mancato pagamento della contribuzione|mahngebuhren?|verzugszinsen|saumniszuschlag|verspatungszuschlag|recargo por demora|intereses de demora|penalizacion|aanmaningskosten|incassokosten|boete|penalite de retard|majoration de retard|frais de retard|amende|multa por atraso|juros de mora)\b"#
        let conditional = #"\b(?:if not paid|in case of|may apply|will apply|in caso di|potrebbero essere|en cas de|bei verspatet\w*|en caso de|indien niet|em caso de)\b"#
        let subject = fold(document.subject)
        if subject.regexRange(penalty) != nil && subject.regexRange(conditional) == nil { return true }
        guard !statesSubscription(document) else { return false }
        let opening = document.lines.prefix(4).filter { !isFooter($0) }.map(fold)
        return opening.contains { $0.regexRange(penalty) != nil && $0.regexRange(conditional) == nil }
    }

    /// A promotion: it invites the reader to start, try or claim something, from a promotional address or with an offer
    /// in its subject or a price that only follows a free or discounted introduction, and carries nothing of the reader's
    /// own account (a reference, an issued bill, a payment made, a confirmed renewal or purchase).
    static func isPromotion(_ document: Document) -> Bool {
        let address = MerchantResolver.parseSender(document.sender)?.address.lowercased() ?? ""
        let local = address.components(separatedBy: "@").first ?? ""
        // A mailing address ("newsletter@", "promo@") or a mailing subdomain ("@nl.brand.example", "@news.brand.example").
        // "info@" and "comunicazioni@" send bills and confirmations as often as offers: they say nothing on their own.
        let mailing = #"(?:promo\w*|promotion\w*|newsletters?|news|marketing|offers?|offert[ae]|angebote?|deals?|aanbieding\w*|ofertas?|promocoes|campaign\w*|campagn\w*|noticias|nieuwsbrief|nachrichten|actualites|novedades|novita)"#
        let subdomains = (address.components(separatedBy: "@").last ?? "").components(separatedBy: ".").dropLast(2)
        let promoSender = local.regexRange("(?:^|[-_.])" + mailing + "(?:$|[-_.])") != nil ||
            subdomains.contains { $0.regexRange("^(?:nl|em|e|mail(?:ing)?|" + String(mailing.dropFirst(3).dropLast(1)) + ")$") != nil }
        let offerSubject = #"\b(?:approfitta|prova gratis|provalo gratis|try (?:it )?(?:for )?free|claim|get \d+ months?|in esclusiva|offerta esclusiva|exclusive offer|offre exclusive|exklusiv\w*|oferta exclusiva|exclusief|essayez|jetzt testen|non perder\w*|don.t miss|ne manquez pas|verpasse nicht|no te pierdas|mis het niet|nao perca|(?:riattiva|reactivate|restart|reprends|reprenez|reaktiviere\w*|reactiva|heractiveer|reativ\w*)\s+(?:il tuo |your |votre |ton |dein\w* |ihr\w* |tu |je |uw |o seu )?(?:periodo di prova|free trial|trial|essai|probeabo|testzeitraum|prueba|proefperiode|periodo de teste)|\d+ (?:mesi|months?|mois|monate?|meses|maanden|giorni|days|jours|tage|dias|dagen|settimane|weeks|semaines|wochen|semanas|weken) (?:gratis|free|gratuit\w*|kostenlos|gratuitos?|offert\w*|in regalo)|gratis \d+ (?:giorni|mesi|days|months|jours|mois|tage|monate|dias|meses|dagen|maanden)|\d+ ?(?:€|euro\b|eur\b).{0,15}\b(?:di )?(?:sconto|discount|remise|rabatt|descuento|korting|desconto)|\d+ ?(?:€|euro|eur) (?:se|if|si|wenn|als)\b)"#
        let introThen = #"\b(?:gratis|free|gratuit\w*|kostenlos|gratuito|\d+[.,]\d{2} ?(?:€|eur)|(?:€|\$|£) ?\d+[.,]\d{2})\b.{0,80}\b(?:poi|then|puis|ensuite|danach|anschliessend|luego|despues|daarna|depois)\b.{0,20}\d"#
        let subjectOffer = fold(document.subject).regexRange(offerSubject) != nil
        let text = fold(([document.subject] + document.lines.filter { !isFooter($0) }).joined(separator: "\n"))
        // A discount or saving on the reader's bill, offered on a condition or with a call to action, in any language.
        let discount = #"(?:\b(?:rabatt|ermassigung|sconto|riduzione|remise|reduction|descuento|rebaja|korting|discount|desconto|savings?|save)\b|\b\d+[.,]?\d*\s?(?:€|£|\$|euro\b|eur\b)?\s*off\b|(?:€|£|\$)\s?\d+[.,]?\d*\s*off\b)"#
        let condition = #"\b(?:wenn (?:sie|du)|falls (?:sie|du)|if you|when you|se (?:aggiungi|attivi|passi|scegli|sottoscrivi|aderisci)|en (?:ajoutant|passant|souscrivant|choisissant|optant)|si vous (?:ajoutez|passez|souscrivez)|si (?:anades|contratas|cambias|eliges|te pasas)|als (?:je|u) (?:nu )?\w+|se (?:adicionar|juntar|aderir|mudar))\b"#
        let action = #"\b(?:jetzt|now|today|ora|subito|adesso|maintenant|des maintenant|j'en profite|profitez|ahora|ya|nu|agora|ja|deal|angebot sichern|sichern|get|grab|claim|pak|consigue|activa|attiva|scopri|decouvr\w*|entdeck\w*|descubr\w*|ontdek\w*|aproveit\w*|approfitta|profite\w*|aprovecha)\b"#
        let actionLine = document.lines.contains { line in
            line.count <= 40 && moneyTokens(in: line).isEmpty && !isFooter(line) && fold(line).regexRange(action) != nil
        }
        // A discount the reader already pays with ("Treuerabatt -3,00 €", "inkl. 5 € Rabatt", "discount included") is part
        // of a bill or a price, not an offer.
        let applied = #"\b(?:incl\w*|inkl\w*|inbegriffen|enthalten|berucksichtigt|abgezogen|includ\w*|inclus\w*|compres[oa]|applicat[oa]|applied|appliquee?|angewendet|aplicad[oa]|toegepast|verrekend|already|gia|deja|bereits)\b"#
        let offeredDiscount = document.lines.contains { line in
            let folded = fold(line)
            guard !isFooter(line), folded.regexRange(discount) != nil else { return false }
            let negative = line.regexRange(#"(?:^|\s)[-−–]\s?(?:[€£$]\s?)?\d"#) != nil
            return !negative && !isTotalLine(line) && folded.regexRange(applied) == nil
        }
        let discountOffer = offeredDiscount && (text.regexRange(condition) != nil || actionLine)
        let invites = subjectOffer || discountOffer || document.lines.contains(where: isInvitation)
        guard invites else { return false }
        let conditionalPrice = text.regexRange(introThen) != nil
        guard promoSender || subjectOffer || conditionalPrice || discountOffer else { return false }
        if labeledReference(in: document.lines) != nil || issuesBill(document) || statesPaid(document.subject + "\n" + document.text) ||
            statesDuePayment(text) || statedDueDate(in: document) != nil || invoiceDueDate(document) != nil ||
            statesSettled(document) || statesIssuedPolicy(document) || announcesReadySubscription(document.subject + "\n" + document.text) ||
            statesCompletedOwnPayment(document) || (!(promoSender && subjectOffer) && statesOwnAccountEvent(document)) {
            return false
        }
        return true
    }

    /// An event of the reader's own subscription, stated to them outside any offer line: it was cancelled or ends on a
    /// date, it renews or will be charged or collected, its price changes, its trial ends, a payment failed, a plan change
    /// or purchase is confirmed. A mail that says one of these is an account mail; a discount it then offers is a
    /// secondary section.
    static func statesOwnAccountEvent(_ document: Document) -> Bool {
        let event = #"\b(?:cancell?ed|terminated|disdett[oa]|abbiamo disdetto|annullat[oa]|cessat[oa]|resilie\w*|annule\w*|gekundigt|storniert|beendet|cancelad[oa]|dado de baja|opgezegd|geannuleerd|beeindigd|encerrad[oa]|(?:ends|expires|will (?:end|expire)|runs out) on|(?:termina|scade|finisce) il|resta attiv[oa] fino al|(?:se termine|expire|prend fin) le|endet am|lauft am|(?:termina|vence|caduca|finaliza) el|(?:eindigt|verloopt|stopt) op|(?:termina|expira|vence) em|(?:keep|continue) (?:watching|using|listening|reading)\b.{0,20}\buntil|renews (?:on|automatically|every|each)|will (?:be )?renew\w*|si rinnov\w*|verra rinnovat\w*|se renouvelle|sera renouvele\w*|verlangert sich|wird\b.{0,30}\bverlangert|se renueva|se renovara|wordt\b.{0,30}\bverlengd|is verlengd|sera renovad\w*|se renova|will be (?:charged|debited|billed|collected)|we.ll (?:charge|collect|debit|bill)|we will (?:charge|collect|debit|bill)|sara addebitat\w*|verra addebitat\w*|addebiteremo|sera preleve\w*|nous preleverons|wird\b.{0,40}\b(?:abgebucht|eingezogen|belastet)|buchen\b.{0,40}\bab|se cargara|cobraremos|cargaremos|wordt\b.{0,40}\bafgeschreven|schrijven\b.{0,40}\baf|sera cobrad\w*|cobraremos|will cost|costera|coutera|kostet (?:ab|kunftig|dann)|ab (?:dem )?\d.{0,30}\bzahlen (?:sie|du)|zahlen (?:sie|du) ab (?:dem )?\d|costara|kost (?:voortaan|vanaf)|betaal je (?:voortaan|vanaf)|custara|passera (?:ensuite )?a|(?:couldn.t|could not|were unable to|weren.t able to) (?:charge|collect|process|take)|non (?:siamo riusciti|e stato possibile) (?:a |ad )?(?:addebitare|incassare|elaborare)|n.avons pas pu (?:prelever|debiter|encaisser|traiter)|konnten\b.{0,40}\bnicht (?:abbuchen|einziehen|belasten|verarbeiten)|no (?:hemos )?(?:podido|pudimos) (?:cobrar|cargar|procesar)|konden\b.{0,40}\bniet (?:afschrijven|innen|incasseren|verwerken)|nao conseguimos (?:cobrar|processar)|(?:wechsel|switch|change|cambio|changement|passaggio|overstap|mudanca|upgrade|downgrade)\b.{0,60}\b(?:confirmed|bestatigt|confermat[oa]|confirme\w*|confirmad[oa]|bevestigd)|is (?:now )?active|e (?:ora )?attiv[oa]|est (?:desormais )?actif|ist (?:jetzt )?aktiv|esta (?:ya )?activ[oa]|is (?:nu )?actief|esta ativ[oa])\b"#
        let lines = document.lines.filter { !isFooter($0) && !isInvitation($0) && !isConditionalOffer($0) }
        let subject = fold(document.subject)
        if speaksToReader(subject), !namesThirdPartyLifecycle(document.subject), subject.regexRange(event) != nil { return true }
        return lines.contains { line in
            let folded = fold(line)
            return folded.regexRange(event) != nil && (speaksToReader(folded) || addressesReaderDirectly(folded))
        }
    }

    /// A mail whose point is an action other than paying: submit a meter reading, update or confirm details, complete a
    /// profile, book an appointment. With no amount printed and nothing saying a bill or charge is coming or done, it is
    /// not a billing event.
    static func requestsNonPaymentAction(_ document: Document) -> Bool {
        let action = #"\b(?:autolettur\w*|lettura (?:del |dei )?contator\w*|letture? (?:del )?(?:gas|luce|acqua)|meter readings?|read(?:ing)? your meter|submit (?:a |your )?(?:meter )?reading|releve\w* (?:de |du |des )?compteur\w*|auto-?releve\w*|index (?:de |du )?compteur|zahlerstand\w*|zahlerablesung|ablesung|autolectura|lectura (?:de |del )?contador\w*|meterstand\w*|meteropname|leitura (?:do )?contador|autoleitura|update your (?:details|information|personal (?:details|data)|contact details|address|profile)|aggiorna(?:re)? i (?:tuoi )?dati|conferma(?:re)? (?:il tuo )?(?:indirizzo|email|recapito)|mettez a jour vos (?:coordonnees|informations|donnees)|confirmez votre (?:adresse|e-?mail)|aktualisieren sie ihre (?:daten|angaben|adresse|kontaktdaten)|bestatigen sie ihre (?:adresse|e-?mail)|actualiza tus datos|confirma tu (?:direccion|correo)|werk je gegevens bij|controleer je gegevens|bevestig je (?:adres|e-?mail)|confirm your (?:address|email|details)|complete your profile|completa (?:il tuo )?profilo|completez votre profil|vervollstandigen sie ihr profil|completa tu perfil|vul je profiel aan|book (?:an|your) appointment|prenota (?:un|il tuo) appuntamento|prenez rendez-vous|termin vereinbaren|(?:pide|reserva) (?:una )?cita|maak een afspraak)\b"#
        let lines = ([document.subject] + document.lines.filter { !isFooter($0) }).map(fold)
        guard lines.contains(where: { $0.regexRange(action) != nil }) else { return false }
        let invitations = document.invitationIndices
        let priced = document.allOccurrences.contains { $0.money.hasMarker && !invitations.contains($0.line) }
        let text = document.subject + "\n" + document.text
        return !priced && !issuesBill(document) && !statesDuePayment(text) && !statesPaid(text) && !requestsPayment(text) &&
            statedChargeDate(in: document) == nil && invoiceDueDate(document) == nil && statedDueDate(in: document) == nil &&
            !statesSettled(document) && !statesOwnAccountEvent(document) && !statesCompletedOwnPayment(document)
    }

    /// "Votre paiement a bien été effectué", "il pagamento è andato a buon fine", "payment received", "Ihre Zahlung ist
    /// eingegangen", "tu pago se ha realizado", "je betaling is geslaagd": the reader's own payment to the sender completed,
    /// in the subject or the opening. A payment-method update, a failure, a refund, a payment to the reader or a reminder of
    /// a payment due is not that.
    static func statesCompletedOwnPayment(_ document: Document) -> Bool {
        guard document.channel == .direct else { return false }
        let completed = #"\b(?:payment|pagamento|paiement|versement|zahlung|pago|betaling|pagament\w*)\b.{0,40}\b(?:was successful|successful|succeeded|has been (?:received|completed|processed|made|confirmed)|was (?:received|completed|processed|made|confirmed)|is (?:complete|completed|confirmed)|received|confirmed|complete|(?:e )?andato a buon fine|(?:e )?stato (?:ricevuto|effettuato|completato|registrato|accreditato|confermato)|ricevuto|effettuato|confermato|completato|a (?:bien )?ete (?:effectue|recu|accepte|enregistre|valide|confirme)e?|bien recu|(?:est )?confirme|effectue|recu|(?:ist )?eingegangen|ist erfolgt|erfolgreich|wurde (?:erfolgreich )?(?:durchgefuhrt|verbucht|empfangen|erhalten|bestatigt)|erhalten|bestatigt|se ha (?:realizado|recibido|completado|procesado|confirmado)|(?:ha sido|fue) (?:realizado|recibido|procesado|completado|confirmado)|realizado|recibido|confirmado|con exito|(?:is )?(?:geslaagd|ontvangen|gelukt|verwerkt|bevestigd))\b|\b(?:we(?:'ve| have) received your payment|thank(?:s| you) for your payment|abbiamo ricevuto il (?:tuo |suo )?pagamento|grazie per il (?:tuo |suo )?pagamento|nous avons (?:bien )?recu votre paiement|merci pour votre paiement|wir haben (?:ihre|deine) zahlung (?:erhalten|empfangen)|(?:vielen )?dank fur (?:ihre|deine) zahlung|hemos recibido (?:tu|su) pago|gracias por (?:tu|su) pago|we hebben (?:je|uw) betaling ontvangen|bedankt voor (?:je|uw) betaling)\b"#
        let negated = #"\b(?:not|non|pas|nicht|kein\w*|no|niet|nog|nao|yet|ancora|encore|noch|todavia|unable|failed|declined|unsuccessful|fehlgeschlagen|abgelehnt|echoue|refuse|rifiutat\w*|rechazad\w*|mislukt|geweigerd)\b"#
        let excluded = #"\b(?:payment (?:method|details|information)|metodo di pagamento|dati di pagamento|moyen de paiement|coordonnees bancaires|zahlungs(?:methode|art|mittel|daten|informationen)|metodo de pago|datos de pago|betaalmethode|betaalgegevens|refund\w*|rimbors\w*|rembours\w*|erstatt\w*|reembols\w*|terugbetal\w*|reminder|promemoria|rappel|erinnerung|zahlungserinnerung|recordatorio|herinnering|due|scadenza|echeance|fallig|vencimiento|vervaldatum|will be|sara|sera|wird|sera|wordt)\b"#
        let opening = ([document.subject] + document.lines.filter { !isFooter($0) }.prefix(4)).map(fold)
        // Whose payment: "your payment", "il tuo pagamento", "votre paiement", a bare "payment received" or "il pagamento",
        // or "we've received your payment". "The buyer's payment", "Zahlung von …", "pago del cliente" belong to someone else.
        let ownPayment = #"(?:^|[^\w'’]\s*)(?:(?:your|il tuo|il suo|tuo|suo|votre|ton|ihre?|deine?|tu|su|je|jouw|uw|o seu|a sua|seu|sua)\s+(?:[\w-]+\s+){0,2}|(?:the|il|le|la|die|el|de|het|o|a|l')\s*)?$"#
        let receivedYours = #"\b(?:we(?:'ve| have) received your payment|thank(?:s| you) for your payment|abbiamo ricevuto il (?:tuo |suo )?pagamento|grazie per il (?:tuo |suo )?pagamento|nous avons (?:bien )?recu votre paiement|merci pour votre paiement|wir haben (?:ihre|deine) zahlung (?:erhalten|empfangen)|(?:vielen )?dank fur (?:ihre|deine) zahlung|hemos recibido (?:tu|su) pago|gracias por (?:tu|su) pago|we hebben (?:je|uw) betaling ontvangen|bedankt voor (?:je|uw) betaling)\b"#
        let noun = #"\b(?:payment|pagamento|paiement|versement|zahlung|pago|betaling|pagament\w*)\b"#
        let stated = opening.contains { line in
            guard line.regexRange(completed) != nil, line.regexRange(negated) == nil,
                  line.regexRange(excluded) == nil else { return false }
            if line.regexRange(receivedYours) != nil { return true }
            guard let first = line.regexRange(noun) else { return false }
            let before = String(line[..<first.lowerBound])
            let clause = before.components(separatedBy: CharacterSet(charactersIn: ",;:!.")).last ?? before
            // "Payment from …", "Zahlung von Ihrem Mieter", "pago del comprador": someone else's payment.
            let after = String(line[first.upperBound...].prefix(40))
            let party = #"(?:buyer|customer|client|tenant|guest|donor|member|acquirente|compratore|cliente|inquilin[oa]|ospite|donatore|acheteur|locataire|hote|donateur|kaufer\w*|kunde\w*|mieter\w*|gast\w*|spender\w*|comprador\w*|huesped|donante|koper|klant|huurder|donateur)"#
            let fromParty = #"^\s*(?:(?:from|von|vom|de la part d\w*|da parte d\w*|by)\b(?! (?:ihnen|dir|you)\b)|(?:da|dal|dalla|dell[ao']?|de|du|des|del|van|der|des)\s+(?:(?:the|il|la|l'|le|votre|vostr\w*|tuo|tua|ihre\w*|seine\w*|tu|su|je|uw|de|het|el|los|las|der|die|des)\s+)?"# + party + ")"
            if after.regexRange(fromParty) != nil { return false }
            return clause.regexRange(ownPayment) != nil
        }
        guard stated else { return false }
        // Money for the reader, or a sale the reader now has to fulfil: "you've been paid", "payout", "please ship the item".
        let toReader = #"\b(?:you(?:'ve| have)? (?:been paid|received a payment|got paid)|payout|hai ricevuto un pagamento|accredit\w*|vous avez recu un paiement|versement (?:de|du) (?:vos|votre)|sie haben eine zahlung erhalten|auszahlung|gutschrift|has recibido un pago|abono|je hebt een betaling ontvangen|uitbetaling|voce recebeu um pagamento|ship (?:the|your|it)|please ship|spedisci|spedire l'articolo|expediez|envoyez l'article|versende\w*|verschicke\w*|envia el articulo|enviar el articulo|verzend\w*|fulfil\w*)\b"#
        guard fold(document.subject + "\n" + document.text).regexRange(toReader) == nil else { return false }
        let text = document.subject + "\n" + document.text
        return !paysTheReader(document) && !isPromotion(document) && subjectStatus(document.subject) == nil &&
            !document.lines.contains(where: statesFailedCharge) && !statesDuePayment(text) && !requestsPayment(text)
    }

    /// "We couldn't charge your card", "non siamo riusciti ad addebitare", "nous n'avons pas pu prélever", "konnten … nicht
    /// abbuchen", "no hemos podido cobrar", "konden … niet afschrijven", "não conseguimos cobrar": a charge that failed.
    static func statesFailedCharge(_ line: String) -> Bool {
        let failed = #"\b(?:(?:couldn.t|could not|were unable to|weren.t able to) (?:charge|collect|process|take)|non (?:siamo riusciti|e stato possibile) (?:a |ad )?(?:addebitare|incassare|elaborare)|n.avons pas pu (?:prelever|debiter|encaisser|traiter)|konnten\b.{0,40}\bnicht (?:abbuchen|einziehen|belasten|verarbeiten)|no (?:hemos )?(?:podido|pudimos) (?:cobrar|cargar|procesar)|konden\b.{0,40}\bniet (?:afschrijven|innen|incasseren|verwerken)|nao conseguimos (?:cobrar|processar))\b"#
        return fold(line).regexRange(failed) != nil
    }

    /// The reader as the grammatical subject or object of a sentence: "you", "Sie zahlen", "ti", "vous", "te", "je".
    static func addressesReaderDirectly(_ folded: String) -> Bool {
        folded.regexRange(#"\b(?:you|you'll|you've|we've|ti|vi|vous|sie|du|dich|dir|te|tu|usted|u|je|jij|voce|lhe)\b"#) != nil
    }

    /// "Il tuo ordine … è stato annullato", "Il pagamento a SHOP è stato annullato", "your payment was declined" for an order:
    /// a cancelled or failed order or single payment, not a subscription, membership, plan, policy or contract.
    static func concernsOrderOrPayment(_ document: Document) -> Bool {
        let object = #"\b(?:ordine|order|commande|bestellung|auftrag|pedido|bestelling|encomenda|pagamento|payment|paiement|zahlung|pago|betaling|acquisto|purchase|achat|kauf|compra|aankoop|transazione|transaction)\b"#
        let contract = #"\b(?:subscri\w*|abbonament\w*|abonnement\w*|abo|suscrip\w*|assinatura|lidmaatschap|mitgliedschaft|membership|iscrizione|tessera|plan|piano|forfait|tarif\w*|polizz\w*|policy|police|versicherung\w*|poliza|polis|apolice|contratt\w*|contract\w*|contrat|vertrag\w*|contrato|premium|bolletta|bill|rata|instal+ment|lastschrift\w*|sepa|mandat\w*|domicilia\w*|rechnung\w*|fattura|facture|factura|factuur|fatura|invoice)\b"#
        let opening = ([document.subject] + Array(document.lines.prefix(5))).map(fold).joined(separator: "\n")
        return opening.regexRange(object) != nil && opening.regexRange(contract) == nil &&
            opening.regexRange(continuedAccess) == nil
    }

    /// "La tua iscrizione a Prime si rinnoverà", "your membership of Club Plus renews": the membership the renewal names.
    static func renewedMembership(in document: Document) -> String? {
        let pattern = #"(?i:iscrizione|abbonamento|adesione|tessera|membership|subscription|abonnement|adhésion|mitgliedschaft|abo|suscripción|membresía|lidmaatschap|assinatura)\s+(?i:a|al|alla|all'|to|of|for|à|au|à la|bei|für|zu|de|del|a la|van|bij|op|ao|à)\s+((?:\p{Lu}[\p{L}\p{N}+&'-]*)(?:\s+\p{Lu}[\p{L}\p{N}+&'-]*){0,2})"#
        let renewal = #"\b(?:renew\w*|rinnov\w*|renouvel\w*|verlanger\w*|verlangert|renova\w*|verleng\w*)\b"#
        let possessive = #"(?:\b(?i:your|la tua|il tuo|votre|ihre?|deine?|tu|je|uw|a sua|o seu)\s+)((?:\p{Lu}[\p{L}\p{N}+&'-]*)(?:\s+\p{Lu}[\p{L}\p{N}+&'-]*){0,2})\s+(?i:membership|subscription|abonnement|mitgliedschaft|lidmaatschap|abo)\b"#
        for line in document.lines where fold(line).regexRange(renewal) != nil {
            if let name = firstMatch(pattern, in: line)?[1] ?? firstMatch(possessive, in: line)?[1] { return name }
        }
        return nil
    }

    /// A product that is the recipient of a box or a delivery, a pet or a person: "for Luna", "Luna's box", "la box di Luna",
    /// or a bare name that only ever stands as someone doing something ("Luna tornerà presto a leccarsi i baffi").
    static func isRecipientName(_ product: String, in document: Document) -> Bool {
        guard product.regexRange(#"^\p{Lu}\p{Ll}+$"#) != nil else { return false }
        let name = NSRegularExpression.escapedPattern(for: product)
        let parcel = #"(?i:\b(?:box|bowl|parcel|delivery|meal|meals|food|treats|ciotola|pacco|consegna|pappa|colis|livraison|gamelle|paket|lieferung|napf|caja|entrega|comida|doos|levering|voer|caixa|entrega|racao)\s+(?:\w+\s+){0,2}(?:for|per|pour|f[üu]r|para|voor|di|de|du|von|van|of)\s+)"#
        let recipient = parcel + name + #"\b|\b"# + name + #"(?:'s|’s|s)\s+(?i:box|bowl|order|delivery|food|menu|meals|treats)\b"#
        if document.lines.contains(where: { $0.regexRange(recipient) != nil }) { return true }
        guard !document.subject.contains(product), !document.sender.contains(product) else { return false }
        let near = #"\b(?:subscri\w*|abbonament\w*|abonnement|abo|plan|piano|box|pacchett\w*|bundle|tier|edition|formula|formule|tarif\w*|membership|iscrizione|mitgliedschaft|suscripcion|lidmaatschap|assinatura)\b"#
        let sentences = document.lines.flatMap { $0.components(separatedBy: CharacterSet(charactersIn: ".!?")) }
        let mentions = sentences.filter { $0.regexRange(#"\b"# + name + #"\b"#) != nil }
        return !mentions.isEmpty && mentions.allSatisfy { line in
            moneyTokens(in: line).isEmpty && fold(line).regexRange(near) == nil
        }
    }

    /// "Polizza acquistata con successo", "purchased successfully", "achat confirmé", "erfolgreich abgeschlossen", or thanks for
    /// choosing together with the reader's policy or plan active from a date: a purchase settled as a confirmed renewal is.
    static func statesSettledPurchase(_ document: Document) -> Bool {
        let success = #"\b(?:(?:acquistat[oa]|sottoscritt[oa]|attivat[oa]) con successo|(?:purchased|bought|completed) successfully|successfully (?:purchased|bought)|purchase (?:is )?(?:complete|completed|confirmed)|(?:achat|souscription|commande) (?:confirme\w*|effectue\w*|reussi\w*)|(?:achete|souscrit)e? avec succes|erfolgreich (?:abgeschlossen|gekauft|erworben)|(?:abschluss|kauf) (?:bestatigt|erfolgreich)|(?:contratad[oa]|comprad[oa]|adquirid[oa]) con exito|compra (?:confirmada|completada)|succesvol (?:afgesloten|gekocht|aangeschaft)|aankoop (?:bevestigd|voltooid)|(?:contratad[oa]|comprad[oa]|adquirid[oa]) com sucesso|compra (?:confirmada|concluida))\b"#
        let chose = #"\b(?:thanks?(?: you)? for choosing|grazie per (?:aver|avere) scelto|merci d'avoir choisi|danke,? dass sie sich fur\b.{0,40}\bentschieden|gracias por elegir|bedankt voor (?:het kiezen|je keuze)|obrigad[oa] por escolher)\b"#
        let active = #"\b(?:will be|is|sara|e|sera|est|ist|wird|estara|esta|is vanaf|wordt|estara|fica)\s+(?:active|attiv[oa]|actif|active|aktiv|activa|actief|ativa)\s+(?:from|dal|du|a partir du|ab|desde|vanaf|a partir de)\b"#
        // "L'acquisto … è andato a buon fine", "your purchase went through", "votre achat a bien été effectué", "Kauf
        // abgeschlossen", "tu compra se ha completado": the purchase noun and a completion, near each other.
        let purchase = #"\b(?:acquist[oi]|sottoscrizione|purchase|achat|souscription|kauf|abschluss|compra|contratacion|aankoop|afsluiting|aquisicao|contratacao)\b"#
        let completed = #"\b(?:andat[oa] a buon fine|completat[oa]|concluso|riuscit[oa]|went through|(?:is|was|has been) (?:complete|completed|successful|processed)|completed|successful|(?:a (?:bien )?ete |est )?(?:effectue|finalise|valide|confirme|reussi)e?|abgeschlossen|erfolgreich|bestatigt|(?:se )?(?:ha )?(?:completad[oa]|realizad[oa]|confirmad[oa])|correctamente|con exito|(?:is )?(?:voltooid|gelukt|geslaagd|bevestigd|afgerond)|(?:foi )?(?:concluid[oa]|confirmad[oa]|realizad[oa])|com sucesso)\b"#
        let lines = ([document.subject] + document.lines.filter { !isFooter($0) && !isInvitation($0) && !isConditionalOffer($0) }).map(fold)
        if lines.contains(where: { $0.regexRange(success) != nil }) { return true }
        if lines.contains(where: { line in
            guard let noun = line.regexRange(purchase) else { return false }
            let after = String(line[noun.upperBound...].prefix(80))
            let before = String(line[..<noun.lowerBound].suffix(30))
            return after.regexRange(completed) != nil || before.regexRange(#"\b(?:successful|completed|confirmed)\s*$"#) != nil
        }) && speaksToReader(lines.joined(separator: "\n")) { return true }
        let text = lines.joined(separator: "\n")
        return text.regexRange(chose) != nil && text.regexRange(active) != nil
    }

    /// A renewal or a purchase the mail confirms as done.
    static func statesSettled(_ document: Document) -> Bool {
        statesSettledRenewal(document) || statesSettledPurchase(document) || statesIssuedPolicy(document)
    }

    /// The premium or total an attached contract or invoice states: the reader's own document, never an offer.
    static func attachmentPremium(_ document: Document, excluding offered: Set<Decimal>) -> Occurrence? {
        let label = #"\b(?:premi[ou]m?\w*|prime\w*|primas?|premie\w*|beitrag\w*|jahresbeitrag|total\w*|totale|importo\w*|montant|betrag|gesamt\w*|importe|bedrag|totaal|valor|amount)\b"#
        let found = occurrences(in: document.attachmentLines).filter {
            $0.money.hasMarker && $0.money.value > 0 && !offered.contains($0.money.value) && !isSecondaryLine($0.label) &&
                (isTotalLine($0.label) || fold($0.label).regexRange(label) != nil)
        }
        guard let first = found.first, Set(found.map(\.money.value)).count == 1 else { return nil }
        return first
    }

    /// A subject or opening heading that frames cancelling, withdrawing or ending a contract as a topic: a guide or how-to.
    static func framesLifecycleAsTopic(_ document: Document) -> Bool {
        let topic = #"\b(?:(?:guida|guide|guia|gids|ratgeber|leitfaden|handleiding)\b.{0,30}\b(?:disdett\w*|recess\w*|disdir\w*|cancel\w*|annull\w*|resili\w*|kundig\w*|baja|cancelac\w*|opzeg\w*|cancelamento|rescis\w*)|come (?:disdire|recedere|annullare|cancellare|dare disdetta)|how to (?:cancel|terminate|end|get out of|unsubscribe)|guide to (?:cancel\w*|terminat\w*)|comment (?:resilier|annuler|mettre fin)|guide (?:de|pour) (?:la )?resiliation|so kundig\w*|kundigung\w*:? so geht|wie (?:sie|du)\b.{0,30}\bkundig\w*|como (?:cancelar|dar(?:se)? de baja|rescindir)|guia para (?:cancelar|dar de baja)|hoe (?:zeg je\b.{0,30}\bop\b|(?:kun je |kan ik )?(?:\w+ )?opzeggen)|zo zeg je|como cancelar|como rescindir)\b"#
        return ([document.subject] + document.lines.prefix(3)).contains { fold($0).regexRange(topic) != nil }
    }

    /// A completed cancellation of the reader's own contract: "abbiamo ricevuto la tua disdetta", "your cancellation is confirmed".
    static func statesCompletedCancellation(_ line: String) -> Bool {
        let done = #"\b(?:abbiamo (?:ricevuto|registrato|elaborato) la (?:tua|sua) (?:disdetta|richiesta di (?:disdetta|recesso))|la (?:tua|sua) disdetta (?:e|e stata) (?:confermata|registrata|elaborata)|il (?:tuo|suo) (?:contratto|abbonamento|servizio) (?:e stato|verra) (?:disdett|annullat|cessat|chius)[oa]|your cancell?ation (?:is|has been) (?:confirmed|processed|received|complete)|your (?:subscription|contract|plan|account|membership|service) (?:has been|was|is now) (?:cancell?ed|terminated|closed|ended)|we(?:'ve| have) (?:received|processed|confirmed|cancell?ed) your (?:cancell?ation|subscription|contract|plan|membership)|votre (?:resiliation|demande de resiliation) (?:est|a ete) (?:confirmee|enregistree|prise en compte|traitee)|votre (?:contrat|abonnement) a (?:bien )?ete resilie|nous avons (?:bien )?(?:recu|enregistre|traite) votre (?:resiliation|demande de resiliation)|ihre kundigung (?:ist|wurde) (?:bestatigt|eingegangen|bearbeitet|wirksam)|wir haben ihre kundigung (?:erhalten|bestatigt|bearbeitet)|ihr (?:vertrag|abo|abonnement) wurde gekundigt|deine kundigung (?:ist|wurde) (?:bestatigt|eingegangen)|tu (?:baja|cancelacion|solicitud de baja) (?:esta|ha sido) (?:confirmada|procesada|tramitada|registrada)|hemos (?:recibido|tramitado|procesado) tu (?:baja|solicitud de baja|cancelacion)|tu (?:contrato|suscripcion) (?:ha sido|fue) cancelad[oa]|je opzegging is (?:bevestigd|verwerkt|ontvangen)|we hebben je opzegging (?:ontvangen|verwerkt)|je (?:abonnement|contract) is opgezegd|o (?:seu|teu) cancelamento foi (?:confirmado|processado)|recebemos o (?:seu|teu) pedido de cancelamento|a (?:sua|tua) assinatura foi cancelada)\b"#
        return fold(line).regexRange(done) != nil
    }

    /// "Our subscribers", "i nostri abbonati", "nos abonnés", "unsere Abonnenten", "para suscriptores": readers in general.
    static func speaksOfSubscribersInGeneral(_ line: String) -> Bool {
        let general = #"\b(?:(?:our|i nostri|le nostre|nos|unsere[nm]?|nuestr[oa]s|onze|noss[oa]s)\s+(?:\w+\s+)?(?:subscribers|members|readers|abbonati|iscritti|soci|lettori|abonnes|abonnees|lecteurs|abonnenten|mitglieder|leser\w*|suscriptores|abonados|socios|lectores|abonnees|leden|lezers|assinantes|membros|leitores)|(?:for|per (?:gli|i)|pour les|fur|para|voor) (?:subscribers|members|abbonati|iscritti|abonnes|abonnenten|mitglieder|suscriptores|abonados|abonnees|leden|assinantes))\b"#
        return fold(line).regexRange(general) != nil
    }

    /// Long mail made of headlines and links, with no receipt total: an issue of a newsletter or a digest.
    static func isLongDigest(_ document: Document) -> Bool {
        guard document.lines.count >= 50 else { return false }
        return !document.allOccurrences.contains { $0.money.hasMarker && isTotalLine($0.label) && !isSecondaryLine($0.label) }
    }

    /// A cancellation, end or start needs a second-person statement about the reader's own subscription, or a subject saying
    /// so. In a long digest only the subject and the opening lines count; a line about subscribers in general never does.
    static func statesOwnLifecycle(_ document: Document) -> Bool {
        // "Guida pratica alla disdetta", "how to cancel", "so kündigen Sie": cancelling is the topic. Only a completed
        // cancellation of the reader's own contract then counts.
        if framesLifecycleAsTopic(document) {
            return document.lines.filter { !isFooter($0) }.contains { statesCompletedCancellation($0) }
        }
        if statesSignedContract(document) { return true }
        // "La ville résilie son contrat", "Airline cancels its contract": someone else is the party, never the reader.
        let ownSubject = speaksToReader(fold(document.subject)) || !namesThirdPartyLifecycle(document.subject)
        if ownSubject, subjectStatus(document.subject) != nil || announcesStart(document.subject) { return true }
        let lines = isLongDigest(document) ? Array(document.lines.prefix(12)) : document.lines
        let kept = lines.filter { !isFooter($0) && !speaksOfSubscribersInGeneral($0) }
        return speaksToReader(([document.subject] + kept).map(fold).joined(separator: "\n"))
    }

    /// A lifecycle verb in the active third person: "la ville résilie", "airline cancels", "il comune disdice",
    /// "Stadt kündigt", "la empresa cancela", "gemeente zegt … op". Its party is whoever does it, not the reader.
    static func namesThirdPartyLifecycle(_ text: String) -> Bool {
        let active = #"(?i)\b(?:résilie|annule|met fin à|cancels|ends|terminates|scraps|drops|axes|disdice|annulla|revoca|chiude|recede|kündigt|beendet (?:den|die|das|seinen|ihren)|streicht|cancela|rescinde|anula|termina|zegt\b.{0,40}\bop|beëindigt|annuleert|cancela|encerra|rescinde)\b"#
        return text.regexRange(active) != nil
    }

    /// "Si vous optez pour un abonnement annuel…", "if you choose annual…": a conditional offer, not this account's terms.
    static func isConditionalOffer(_ line: String) -> Bool {
        let conditional = #"\b(?:si vous (?:optez|choisissez|passez|souscrivez)|si tu (?:optes|choisis)|if you (?:choose|opt|switch|upgrade|pick|go for|sign up for)|se (?:scegli|opti|passi|sottoscrivi)|wenn sie sich fur|wenn du dich fur|falls sie sich fur|si (?:eliges|optas|te pasas|elige)|als je (?:kiest|overstapt)|als u (?:kiest|overstapt)|se (?:escolher|optar))\b"#
        return fold(line).regexRange(conditional) != nil
    }

    /// A shipping or parcel dispatch notification: a physical goods order, never a subscription.
    static func isShippingNotice(_ document: Document) -> Bool {
        let shipping = #"\b(?:has shipped|order shipped|shipping confirmation|dispatch confirmation|shipment confirmation|out for delivery|confirmation d'envoi|avis d'expedition|a ete expedie\w*|a ete envoye\w*|conferma di spedizione|e stato spedito|ordine spedito|versandbestatigung|wurde versandt|wurde verschickt|confirmacion de envio|tu pedido ha sido enviado|verzendbevestiging|is verzonden|confirmacao de envio|foi enviado)\b"#
        let opening = ([document.subject] + document.lines.prefix(3)).map(fold).joined(separator: "\n")
        return opening.regexRange(shipping) != nil
    }

    /// A trip, a ticket or an event: one purchase, never a subscription period.
    static func isTravelOrEvent(_ document: Document) -> Bool {
        let travel = #"\b(?:booking|reservation|e-?ticket|tickets?|boarding pass|itinerary|flight|prenotazion\w*|bigliett\w*|itinerario|carta d'imbarco|volo|billets?|reservation|vol|itineraire|carte d'embarquement|buchung\w*|reservierung\w*|fahrkarte\w*|flug|reiseplan|bordkarte|reserva\w*|billetes?|vuelo|tarjeta de embarque|localizador|boeking\w*|reservering\w*|kaartje|vlucht|instapkaart|bilhetes?|voo|cartao de embarque|festival|concert\w*|konzert\w*|concierto|open air)\b"#
        let opening = ([document.subject] + document.lines.prefix(3)).map(fold).joined(separator: "\n")
        return opening.regexRange(travel) != nil && !statesSubscription(document)
            || (opening.regexRange(travel) != nil && fold(document.subject).regexRange(travel) != nil)
    }

    /// The expiry of the reader's contract ahead, its date stated or as a delay ("fra due settimane", "in 3 days").
    static func statedExpiry(in document: Document) -> Date? {
        let cue = #"\b(?:will expire|expires?|expiring|is expiring|scadra|scade|in scadenza(?: il)?|coperto fino al(?: giorno)?|valid until|valida? fino al|expirera|expire|arrive a (?:echeance|expiration)|lauft|endet|vence|vencera|caduca|caducara|verloopt|loopt af|expira|vai expirar)\b"#
        let numbers = ["one": 1, "two": 2, "three": 3, "four": 4, "uno": 1, "una": 1, "un": 1, "une": 1, "due": 2, "tre": 3, "quattro": 4, "deux": 2, "trois": 3,
                       "quatre": 4, "ein": 1, "einer": 1, "zwei": 2, "drei": 3, "vier": 4, "dos": 2, "tres": 3, "cuatro": 4, "een": 1, "twee": 2, "drie": 3,
                       "um": 1, "uma": 1, "dois": 2, "duas": 2, "quatro": 4]
        let relative = #"^\s*(?:(?:in|fra|tra|dans|en|over|em|entre)\s+)?(\d{1,3}|one|two|three|four|uno|una|un|une|due|tre|quattro|deux|trois|quatre|ein|einer|zwei|drei|vier|dos|tres|cuatro|een|twee|drie|um|uma|dois|duas|quatro)\s+(days?|giorni|jours|tagen?|dias|dagen|weeks?|settimane|semaines|wochen|semanas|weken)\b"#
        let rests = ([document.subject] + document.lines).flatMap { line -> [String] in
            let folded = fold(line)
            return rangedMatches(cue, in: folded).map { String(folded[$0.range.upperBound...].prefix(60)) }
        }
        // A stated date first; a delay ("fra due settimane") counts from the message date.
        for rest in rests {
            let trimmed = rest.replacingRegex(#"^\s*(?:(?:on|il|le|el|am|op|em|al|the|giorno|day|de|del)\s+)*"#, with: "")
            guard trimmed.regexRange(#"^\d"#) != nil,
                  let date = parseDate(trimmed, in: document, future: true), date > document.date else { continue }
            return date
        }
        for rest in rests {
            guard let match = firstMatch(relative, in: rest), let count = Int(match[1]) ?? numbers[match[1]] else { continue }
            let days = match[2].hasPrefix("d") || match[2].hasPrefix("g") || match[2].hasPrefix("j") || match[2].hasPrefix("t") ? count : count * 7
            return utc.date(byAdding: .day, value: days, to: utc.startOfDay(for: document.date))
        }
        return nil
    }

    /// The reader's own paid subscription or policy reaches its expiry ahead, and the mail neither confirms a
    /// payment for the next term nor says the reader declined it.
    static func renewalComesDue(_ document: Document) -> Bool {
        let declined = #"\b(?:disattivato il rinnovo|hai disdetto|non (?:verra|sara) rinnovat\w*|you (?:turned off|disabled|switched off) (?:auto-?renew\w*|automatic renewal)|you(?:'ve| have) cancell?ed|will not (?:be )?renew\w*|won't renew|not be renewed|ne sera pas renouvele\w*|vous avez (?:desactive le renouvellement|resilie)|wird nicht verlangert|haben\b.{0,30}\bgekundigt|no se renovara|has desactivado la renovacion|has cancelado|wordt niet (?:automatisch )?verlengd|je hebt\b.{0,30}\bopgezegd|nao sera renovad\w*|desativou a renovacao)\b"#
        let text = statements(document).joined(separator: "\n")
        guard statedExpiry(in: document) != nil, text.regexRange(declined) == nil,
              !statesSettled(document), !statesPaid(text), !enrolsContract(document) else { return false }
        // "Votre abonnement expire dans 7 jours" names an expiry ahead, not a past one.
        let ahead = #"\b(?:expir\w*|scad\w*|vence\w*|caduc\w*|lauft|endet|verloopt|expira\w*)\b.{0,15}\b(?:in|dans|fra|tra|en|over|em|soon|bientot|bald|pronto|presto|binnenkort|breve)\b"#
        if fold(document.subject).regexRange(ahead) == nil,
           let status = subjectStatus(document.subject), status == .cancelled || status == .ended { return false }
        return addressesReader(document) || concernsOwnService(document)
    }

    /// A total offered with a monthly alternative of about a tenth to a twelfth of it, on one line: the yearly total.
    static func annualAlternative(of value: Decimal, occurrences: [Occurrence]) -> Occurrence? {
        let monthWord = #"\b(?:mese|al mese|month|a month|per month|mois|par mois|monat|im monat|mes|al mes|maand|per maand|mensal\w*|mensil\w*)\b|/\s*(?:mese|mo|month|mois|monat|mes|maand)\b"#
        let alternative = #"\b(?:oppure|or|ou|oder|o|of)\b"#
        for line in Set(occurrences.filter { $0.money.value == value }.map(\.line)) {
            let priced = occurrences.filter { $0.line == line && $0.money.hasMarker }
            guard priced.count == 2 else { continue }
            let ordered = priced.sorted { $0.money.value > $1.money.value }
            let total = ordered[0], monthly = ordered[1]
            guard monthly.money.value > 0 else { continue }
            let ratio = NSDecimalNumber(decimal: total.money.value / monthly.money.value).doubleValue
            guard (9.0...12.5).contains(ratio), fold(monthly.clause).regexRange(monthWord) != nil,
                  fold(monthly.label + " " + monthly.clause).regexRange(alternative) != nil else { continue }
            return total
        }
        return nil
    }

    /// "12 rate da", "12 instalments of", "12 mensualités de", "12 Raten zu", "12 cuotas de": the count an instalment splits a price in.
    static func instalmentCount(_ occurrence: Occurrence) -> Int? {
        let lead = #"\b(\d{1,2})\s+(?:rate|rata|raten|instal+ments?|monthly (?:instal+ments?|payments)|payments|cuotas|plazos|termijnen|parcelas|prestacoes|mensualites|versements|zahlungen|pagamenti)\s*(?:(?:da|di|of|de|zu|a|van|von|je|each|ciascuna|mensili|mensuelles|monatlich|mensuales|mensais|maandelijks)\s*)*:?\s*$"#
        return firstMatch(lead, in: occurrence.before).flatMap { Int($0[1]) }
    }

    /// The full-term price of a renewal quote: the price an instalment offer splits, or the only price left.
    /// Yearly when its label says so or when the instalments add up to it (within 15%).
    static func renewalTerm(all: [Occurrence], kept: [Occurrence], document: Document) -> (price: Occurrence, yearly: Bool)? {
        let annualLabel = #"\b(?:annual\w*|yearly|annuale|annuo|annua|annuel\w*|jahres\w*|jahrlich\w*|anual\w*|jaar\w*|per year|per anno|par an|pro jahr|al ano|por ano|per jaar)\b"#
        for (index, split) in all.enumerated() {
            guard let count = instalmentCount(split), split.money.value > 0,
                  let price = all[..<index].last(where: { $0.line == split.line && $0.money.hasMarker && instalmentCount($0) == nil }),
                  price.money.value > split.money.value else { continue }
            let sum = NSDecimalNumber(decimal: split.money.value * Decimal(count)).doubleValue
            let total = NSDecimalNumber(decimal: price.money.value).doubleValue
            let adds = abs(sum - total) / total <= 0.15
            let labelled = fold(price.before + " " + price.clause).regexRange(annualLabel) != nil
            return (price, labelled || adds)
        }
        let priced = kept.filter { $0.money.hasMarker && $0.money.value > 0 && !isSecondaryLine($0.label) }
        guard let only = priced.first, Set(priced.map(\.money.value)).count == 1 else { return nil }
        return (only, fold(only.label).regexRange(annualLabel) != nil)
    }

    /// "first month", "primo mese", "premier mois", "erster Monat", "primer mes", "eerste maand", "primeiro mês": the period billed.
    static func firstPeriodCycle(_ text: String) -> BillingCycle? {
        let first = #"\b(?:first|primo|prima|premier|premiere|erste[nrs]?|primer|primera|primeiro|primeira|eerste)\s+"#
        let folded = fold(text)
        let periods: [(BillingCycle, String)] = [(.monthly, "month|mese|mois|monat|mes|maand"), (.weekly, "week|settimana|semaine|woche|semana"),
                                                 (.yearly, "year|anno|annee|jahr|ano|jaar")]
        return periods.first { folded.regexRange(first + "(?:" + $0.1 + ")\\b") != nil }?.0
    }

    static func settled(_ occurrence: Occurrence, document: Document, occurrences: [Occurrence]) -> Money {
        var money = occurrence.money
        money.currency = resolveCurrency(money.currency, stated: nil, document: document, occurrences: occurrences)
        return money
    }

    /// A request to pay by a deadline: "please pay within a week", "Zahlungsfrist", "da pagare entro", "betaaltermijn".
    static func requestsPayment(_ text: String) -> Bool {
        let request = #"\b(?:please pay|pay (?:by|before|within)|payment (?:deadline|due)|bitte (?:bezahle|bezahlen sie|uberweise\w*)|zahlungsfrist|(?:da )?pagare entro|paga entro|scadenza (?:del )?pagamento|veuillez (?:payer|regler)|a regler avant|payez avant|date limite de paiement|por favor,? paga|paga antes|plazo de pago|betaal (?:binnen|voor)|betaaltermijn|pague ate|prazo de pagamento|(?:pay|bezahle|bezahlen sie|paga|pagare|payez|payer|regler|paga|betaal|pague)\b[^\n]{0,30}\b(?:by|before|within|innerhalb|bis|entro|avant|sous|antes|en un plazo de|binnen|voor|ate))\b"#
        return fold(withoutPastTerm(text)).regexRange(request) != nil
    }

    /// A newsletter, digest or guide: editorial content under an unsubscribe footer, with no payment of the reader's.
    static func isEditorial(_ document: Document) -> Bool {
        let editorial = #"\b(?:newsletter|digest|daily|weekly|morning brief\w*|roundup|round-up|this week|top stories|headlines|guide|guida|how to|come (?:fare|disdire|annullare|scegliere)|consigli|tips|rassegna|notiziario|edizione|in evidenza|ultime notizie|guide|comment (?:faire|resilier)|conseils|a la une|ratgeber|tipps|so (?:kundigen|geht)|nachrichten|boletin|guia|como (?:cancelar|hacer)|consejos|titulares|nieuwsbrief|gids|zo (?:zeg|doe) je|tips|nieuws|boletim|dicas|como cancelar|manchetes)\b"#
        let unsubscribe = document.lines.contains { isFooter($0) }
        let subject = fold(document.subject)
        let headlines = document.lines.filter { $0.count >= 25 && $0.count <= 140 && moneyTokens(in: $0).isEmpty }.count
        let editorialSubject = subject.regexRange(editorial) != nil
        guard unsubscribe, editorialSubject || headlines >= 8 else { return false }
        // Nothing paid, due or owed by the reader: no labelled total.
        let totals = document.allOccurrences.contains { $0.money.hasMarker && isTotalLine($0.label) && !isSecondaryLine($0.label) }
        // An issued bill, a settled payment/renewal/policy, a receipt or a signed contract are the reader's own.
        if issuesBill(document) || statesSettledPurchase(document) || statesSettledRenewal(document) ||
            statesIssuedPolicy(document) || enrolsContract(document) || statesSignedContract(document) ||
            statesCompletedOwnPayment(document) || isReceiptSubject(document.subject) { return false }
        return !totals && !concernsOwnService(document) && !announcesReadySubscription(document.subject)
    }

    /// "Fattura … – Ottobre – scadenza 15/11/2026", "Your invoice is ready — due 15 Nov", "Ihre Rechnung … fällig am …":
    /// the due date the subject states for an invoice whose amount is elsewhere (an attachment).
    /// "Rechnungsbetrag: 39,90 €, fällig am 15.03.2026", "da pagare entro il 15/03/2026": the due date a bill states.
    static func statedDueDate(in document: Document) -> Date? {
        let due = #"\b(?:due(?: date| on| by)?|payable by|scadenza|da pagare entro(?: il)?|entro il|echeance|a regler avant le|payable avant le|a payer avant le|fallig(?: am)?|zahlbar bis|vencimiento|vence(?: el)?|a pagar antes del|vervaldatum|te betalen voor|vencimento|vence em)\b[\s:.-]*"#
        for line in [document.subject] + document.lines {
            let folded = fold(line)
            for match in rangedMatches(due, in: folded) {
                let rest = String(folded[match.range.upperBound...].prefix(30))
                guard rest.regexRange(#"^\d|^\p{L}{3,}\.?\s+\d|^\d{1,2}\s+\p{L}{3,}"#) != nil,
                      let date = parseDate(rest, in: document, future: true) else { continue }
                return date
            }
        }
        return nil
    }

    static func invoiceDueDate(_ document: Document) -> Date? {
        let subject = fold(document.subject)
        let invoice = #"\b(?:invoice|bill|fattura|bolletta|facture|rechnung|factura|factuur|fatura|conta)\b"#
        let due = #"\b(?:due(?: date| on| by)?|payable by|scadenza|scade(?: il)?|da pagare entro|entro il|echeance|a regler avant le|payable avant le|fallig(?: am)?|zahlbar bis|vencimiento|vence(?: el)?|vervaldatum|te betalen voor|vencimento|vence em)\b[\s:.-]*"#
        guard subject.regexRange(invoice) != nil,
              let cue = subject.regexRange(due) else { return nil }
        let rest = String(subject[cue.upperBound...].prefix(30))
        guard rest.regexRange(#"^\d|^\p{L}{3,}\.?\s+\d|^\d{1,2}\s+\p{L}{3,}"#) != nil else { return nil }
        return parseDate(rest, in: document, future: true)
    }

    /// An amount stated with its own billing period ("29,90 € monatlich"), outside any instalment plan.
    static func hasRecurringPrice(_ occurrences: [Occurrence]) -> Bool {
        occurrences.contains { !isInstalment($0.clause) && !cycleCues(in: $0.clause).isEmpty }
    }

    /// A reservation, booking, ticket, order or itinerary confirmation, from the subject or the opening lines.
    static func isBooking(_ document: Document) -> Bool {
        let booking = #"\b(?:booking|reservation|e-?ticket|tickets?|boarding pass|itinerary|order (?:confirm\w*|number|no|#)|your order|order|prenotazion\w*|bigliett\w*|itinerario|carta d'imbarco|ordine|reservation|billets?|itineraire|carte d'embarquement|commande|buchung\w*|reservierung\w*|fahrkarte\w*|reiseplan|bordkarte|bestellung\w*|reserva\w*|billetes?|tarjeta de embarque|pedido|boeking\w*|reservering\w*|kaartje|instapkaart|reisschema|bestelling\w*|bilhetes?|cartao de embarque|encomenda|voucher|check-in)\b"#
        let opening = ([document.subject] + document.lines.prefix(3)).map(fold).joined(separator: "\n")
        return opening.regexRange(booking) != nil
    }

    /// A sign-up that also shows its first payment: "Total: $24.40" with tax, or "you were charged".
    static func statesPaidTotal(_ document: Document) -> Bool {
        let tax = #"\b(?:tax|vat|iva|tva|mwst|ust|btw|imposta|impuesto|imposto)\b"#
        return statesPaid(document.text) || fold(document.text).regexRange(tax) != nil
    }

    /// The message says money was paid.
    /// "Avevi pagato la tua polizza in scadenza con carta", "last time you paid with": how the previous term was paid.
    static func withoutPastTerm(_ text: String) -> String {
        let past = #"\b(?:avevi|aveva|avevate) pagato|last time,? you paid|you previously paid|you paid last (?:year|time)|last year,? you paid|l'anno scorso,? (?:hai|avevi) pagato|l'an dernier,? (?:vous avez|tu as) paye|letztes jahr\b.{0,30}\bbezahlt|el ano pasado,? pagaste|vorig jaar,? betaalde je|no ano passado,? (?:voce )?pagou|(?:vous aviez|tu avais) paye|la derniere fois,? vous (?:aviez )?paye|(?:sie hatten|du hattest)\b.{0,40}\bbezahlt|letztes mal\b.{0,30}\bbezahlt|(?:habias|habia|habiais) pagado|la ultima vez pagaste|je had\b.{0,40}\bbetaald|vorige keer betaalde je|voce (?:tinha|havia) pago|da ultima vez pagou"#
        return text.components(separatedBy: "\n").filter { fold($0).regexRange(past) == nil }
            .joined(separator: "\n")
    }

    static func statesPaid(_ text: String) -> Bool {
        let text = withoutPastTerm(text)
        let paid = #"\b(?:paid(?! (?:articles?|content|stor(?:y|ies)|posts?|features?|editions?|issues?|newsletters?|podcasts?|episodes?|pieces?|reads?)\b)|you paid|payment (?:received|confirmed|successful)|charged|pagat[oa]|pagamento (?:ricevuto|confermato|effettuato)|addebitat[oa]|paye|payee|paiement (?:recu|confirme|effectue)|paiement a (?:bien )?ete (?:effectue|recu|accepte)|bezahlt|zahlung (?:erhalten|eingegangen|bestatigt)|abgebucht|pagad[oa]|pago (?:recibido|confirmado|realizado)|cobrad[oa]|betaald|betaling (?:ontvangen|bevestigd)|afgeschreven|pago|pagamento (?:recebido|confirmado|aprovado))\b"#
        return fold(text).regexRange(paid) != nil
    }

    /// A failed payment for a subscription, membership, plan or recurring bill, not a transfer or a one-off order.
    /// "Per non perdere l'accesso", "to keep your access", "pour conserver votre accès", "um Ihren Zugang zu behalten",
    /// "para no perder el acceso", "om je toegang te behouden": a service that continues, so a payment that keeps it going.
    static let continuedAccess = #"\b(?:keep|lose|losing|maintain|retain|perdere|mantenere|conservare|perdre|conserver|garder|maintenir|verlieren|behalten|erhalten|perder|mantener|conservar|verliezen|behouden|houden|manter)\b.{0,30}\b(?:access|accesso|acces|zugang|zugriff|acceso|toegang|acesso|service|servizio|servicio|dienst)\b|\b(?:access|accesso|acces|zugang|zugriff|acceso|toegang|acesso|service|servizio|servicio|dienst)\b.{0,30}\b(?:suspend\w*|interrupt\w*|sospes\w*|interrott\w*|suspendu\w*|interrompu\w*|gesperrt|unterbrochen|suspendid\w*|interrumpid\w*|opgeschort|onderbroken|geblokkeerd|suspens\w*)\b"#

    static func failedPaymentIsRecurring(_ document: Document) -> Bool {
        let bill = #"\b(?:bill|bolletta|fattura|facture|rechnung|factura|factuur|fatura|direct debit|addebito diretto|domiciliazione|sepa|lastschrift|prelevement|domiciliacion|incasso|debito direto|instal+ment|rata|mensualite|rate|cuota|termijn|parcela|premium|premio)\b"#
        let text = statements(document).joined(separator: "\n")
        if text.regexRange(continuedAccess) != nil { return true }
        return text.regexRange(subscriptionNoun) != nil ||
            text.regexRange(recurringTerm) != nil || text.regexRange(bill) != nil
    }

    /// The price change concerns the reader's own plan, subscription, service, renewal or domain,
    /// not a fee schedule or terms update that lists prices in general.
    static func concernsOwnService(_ document: Document) -> Bool {
        let own = #"\b(?:your|tuo|tua|tuoi|vostr[oai]|suo|sua|votre|vos|ton|ta|dein\w*|ihr\w*|euer|tu|tus|su|sus|jouw|uw|je|seu|teu)[\s-]+(?:[\w']+[\s-]+){0,3}(?:plan|subscription|membership|service|tariff|rate|price|renewal|domains?|contract|bill|fee|piano|abbonamento|tariffa|offerta|servizio|contratto|prezzo|rinnovo|domini?o?|canone|bolletta|forfait|abonnement|tarif|offre|contrat|prix|renouvellement|domaines?|\w*vertrag|preis|dienst|verlangerung|gebuhr|\w*mitgliedschaft|\w*versicherung|\w*verzekering|suscripcion|tarifa|servicio|contrato|precio|renovacion|cuota|tarief|prijs|verlenging|domeinen?|lidmaatschap|plano|assinatura|servico|preco|renovacao|mensalidade|abo)\b|\b(?:you(?:'ll| will) (?:pay|be (?:charged|billed))|pagherai|ti (?:sara|verra) addebitat\w*|vous (?:paierez|serez preleve\w*)|(?:sie zahlen|du zahlst|zahlst du|zahlen sie) (?:kunftig|ab)|pagaras|se te cobrara|betaal je|u betaalt|voce pagara)\b"#
        let label = MerchantResolver.parseSender(document.sender).map { domainLabel($0.domain) } ?? ""
        let renewal = #"\b(?:renew\w*|rinnov\w*|renouvel\w*|verlanger\w*|renova\w*|verleng\w*|expir\w*|scad\w*)\b"#
        for line in statements(document) {
            if line.regexRange(own) != nil { return true }
            // A registrar naming one of the reader's own domains next to its renewal.
            if line.regexRange(renewal) != nil,
               rangedMatches(#"(?<![@\w.-])([a-z0-9][a-z0-9-]{1,62})\.[a-z]{2,}\b"#, in: line).contains(where: { $0.groups[1] != label }) {
                return true
            }
        }
        return false
    }

    /// Lines that can state a billing cycle: the subject, lines with an amount, and lines about
    /// recurring billing or renewal. Instalment plans and unrelated sentences state none.
    static func billingText(_ document: Document) -> String {
        document.cache.billingText {
            let renewalDue = renewalComesDue(document)
            let billing = #"\b(?:bill\w*|charged?|renew\w*|recurring|subscri\w*|membership|plan|price|abbonam\w*|rinnov\w*|addebit\w*|fattur\w*|piano|prezzo|abonn\w*|renouvel\w*|factur\w*|preleve\w*|prix|verlanger\w*|abgebucht|abrechnung\w*|mitgliedschaft|preis|renova\w*|cobr\w*|suscrip\w*|precio|verleng\w*|afschrijv\w*|lidmaatschap|prijs|assinatura|preco|tarif\w*|forfait|abo|pay|pagh\w*|paga\w*|paie\w*|zahl\w*|betaal\w*|invoice|bollett\w*|rechnung|factuur|fatura|period\w*|periode|zeitraum|abrechnungszeitraum|periodo|polizz\w*|copertura|coverage|versicherungs\w*|poliza|apolice|verzekering\w*)\b"#
            let invitations = document.invitationIndices
            let byLine = Dictionary(grouping: document.allOccurrences, by: \.line)
            let offered = renewalDue ? Set<Decimal>() : Set(document.allOccurrences.filter { invitations.contains($0.line) }.map(\.money.value))
            let lines = [document.subject] + document.lines.indices.compactMap { index -> String? in
                guard !document.footerIndices.contains(index) else { return nil }
                let line = document.lines[index]
                let linePrices = (byLine[index] ?? []).map(\.money.value)
                if !linePrices.isEmpty, linePrices.allSatisfy(offered.contains), !isTotalLine(line) { return nil }
                // A short cell ("monatlich", "Billing period: yearly") belongs to the table it sits in.
                guard !isInstalment(line), renewalDue || !invitations.contains(index), !isConditionalOffer(line) else { return nil }
                return (line.count <= 30 || !linePrices.isEmpty || document.foldedLines[index].matchesRegex(billing)) ? line : nil
            }
            return withoutOwnName(lines.joined(separator: "\n"), sender: document.sender)
        }
    }

    /// The text without the sender's own name: "The Ledger Weekly", "Il Settimanale del Borgo", or the words that spell
    /// its domain ("Courrier Hebdomadaire" from courrierhebdomadaire.example). A cadence in a name states no billing cycle.
    static func withoutOwnName(_ text: String, sender: String) -> String {
        guard let parsed = MerchantResolver.parseSender(sender) else { return text }
        var result = text
        let display = (parsed.name ?? "").trimmingCharacters(in: .whitespaces)
        if display.count >= 3, display.contains(" ") {
            result = result.replacingRegex(NSRegularExpression.escapedPattern(for: display), with: " ", options: .caseInsensitive)
        }
        let label = domainLabel(parsed.domain)
        guard label.count >= 6 else { return result }
        // Runs of two to four words whose letters spell the sending domain.
        return result.components(separatedBy: "\n").map { line -> String in
            let words = rangedMatches(#"[\p{L}\p{N}][\p{L}\p{N}'’-]*"#, in: line).map(\.range)
            var cut = [Range<String.Index>]()
            var index = 0
            while index < words.count {
                let match = (2...4).reversed().first { length in
                    index + length <= words.count && compact(String(line[words[index].lowerBound..<words[index + length - 1].upperBound])) == label
                }
                if let length = match {
                    cut.append(words[index].lowerBound..<words[index + length - 1].upperBound)
                    index += length
                } else { index += 1 }
            }
            var trimmed = line
            for range in cut.reversed() { trimmed.replaceSubrange(range, with: " ") }
            return trimmed
        }.joined(separator: "\n")
    }

    /// "Pay in 3 monthly instalments", "in 3 rate mensili", "en 3 fois": a way to split one price, not a cycle.
    static func isInstalment(_ line: String) -> Bool {
        let instalment = #"\b(?:instal+ments?|\d+ (?:rate|rata|raten|cuotas|termijnen|parcelas|prestacoes|mensualites)\b|in \d+ (?:payments|rate|raten|cuotas|plazos|termijnen|parcelas|prestacoes|mensualites|versements|fois|pagamenti|zahlungen)|rate mensili|in rate|a rate|mensualites|en \d+ fois|ratenzahlung|raten|cuotas|a plazos|termijnen|parcelas|prestacoes|pay later)\b"#
        return fold(line).regexRange(instalment) != nil
    }

    /// An expiry or next-renewal date about a year or a month after the message: the period a charge paid for.
    static func cycleFromRenewalDate(in document: Document) -> BillingCycle? {
        let cue = #"\b(?:expires?(?: on)?|expiry(?: date)?|expiration(?: date)?|valid until|renews? on|next renewal|renewal date|scade(?: il)?|scadenza|valid[oa] fino al|rinnovo (?:il|previsto)|expire le|valable jusqu'au|renouvellement le|date d'expiration|lauft am|ablaufdatum|gultig bis|verlangerung am|vence el|vencimiento|valido hasta|renovacion el|verloopt op|geldig tot|vervaldatum|verlenging op|expira em|valido ate|renovacao em|(?:looptijd|durata|duree|laufzeit|duracion|duracao|term|coverage|copertura|dekking)\b[^\n]{0,40}?\b(?:tot|until|fino al|jusqu'au|bis(?: zum)?|hasta(?: el)?|ate))\b"#
        let card = #"\b(?:card|carta|carte|karte|tarjeta|kaart|cartao|visa|mastercard|amex)\b"#
        var found = Set<BillingCycle>()
        for line in document.lines.map(fold) where line.regexRange(card) == nil &&
            line.regexRange(introductoryCue) == nil {
            for match in rangedMatches(cue, in: line) {
                let rest = String(line[match.range.upperBound...].prefix(40))
                guard firstMatch(#"\b\d{4}\b"#, in: rest) != nil,
                      let date = parseDate(rest, in: document, future: true) else { continue }
                let days = date.timeIntervalSince(document.date) / 86_400
                if (335...396).contains(days) { found.insert(.yearly) }
                if (26...33).contains(days) { found.insert(.monthly) }
            }
        }
        return found.count == 1 ? found.first : nil
    }

    /// Names of the reader: the To header, the greeting, and addressee or payer fields.
    static func readerNames(in document: Document) -> [String] {
        var names = [String]()
        if let to = document.recipient {
            let display = to.components(separatedBy: "<").first?.trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'")) ?? ""
            if !display.isEmpty, !display.contains("@") { names.append(display) }
            if let local = firstMatch(#"([A-Za-z0-9._+-]+)@"#, in: to)?[1] {
                names.append(local.replacingRegex(#"[._+-]+"#, with: " "))
            }
        }
        let name = #"(\p{Lu}[\p{L}'’-]+(?:\s+\p{Lu}[\p{L}'’-]+){0,3})"#
        let role = #"(?!\s+(?i:customer|member|user|subscriber|team|community|friend|cliente|utente|abbonat\w*|client|membre|abonne|kunde|kundin|mitglied|nutzer|usuario|socio|klant|lid|gebruiker|assinante))"#
        let greeting = #"(?i:dear|hi|hello|hey|gentile|gent\.(?:mo|ma)|caro|cara|ciao|salve|egregio|bonjour|bonsoir|cher|chere|chère|hallo|liebe|lieber|sehr geehrte[rs]?(?:\s+(?:herr|frau))?|hola|estimad[oa]|querid[oa]|beste|geachte(?:\s+(?:heer|mevrouw))?|beste|ola|olá|prezad[oa])\s+(?:(?i:sig\.(?:ra)?|signor[a]?|mr\.?|mrs\.?|ms\.?|m\.|mme|herr|frau|sr\.?|sra\.?|dhr\.?|mevr\.?)\s+)?"# +
            #"((?>\p{Lu}[\p{L}'’-]+(?:\s+\p{Lu}[\p{L}'’-]+){0,3}))"# + role
        let field = #"(?i:bill(?:ed)? to|sold to|ship to|invoice to|customer(?: name)?|cliente|client|intestatario|intestato a|titolare|kunde|kundin|kundenname|rechnungsempfanger|rechnungsempfänger|titulaire|factur[ée] [àa]|account holder|cardholder|paid by|payer|pagato da|pagatore|payé par|paye par|bezahlt von|zahler|pagado por|pagador|titular|betaald door|klant|pago por)\s*[:\-]?\s*"# + name
        for line in document.lines.prefix(80) {
            for pattern in [#"^\s*"# + greeting, field] {
                if let found = firstMatch(pattern, in: line)?[1] { names.append(found) }
            }
        }
        return names
    }

    /// A proposed merchant that is only the reader's own name.
    static func isReader(_ merchant: String, readers: [String]) -> Bool {
        let words = Set(readers.flatMap { MerchantResolver.words($0) })
        let own = MerchantResolver.words(merchant)
        return !own.isEmpty && own.allSatisfy { words.contains($0) }
    }
}
