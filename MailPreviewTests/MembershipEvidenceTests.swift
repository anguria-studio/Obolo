import Foundation
import OboloCore
import Testing

struct MembershipEvidenceTests {
    private let date = Date(timeIntervalSince1970: 1_767_225_600)

    @Test func introductoryPriceIsEvidenceOnly() throws {
        let suggestion = try #require(MailAnalysis.membershipSuggestion(
            in: ["""
            Your Basic-Fit membership is confirmed.
            First 4-week period: €9.99
            Upgrade your membership to Premium for €29.99 every 4 weeks.
            """],
            subject: "Welcome to Basic-Fit!", sender: "Basic-Fit <membership@example.test>", date: date
        ))
        #expect(suggestion.isMembershipEvidence)
        #expect(suggestion.name == "Basic-Fit")
        #expect(suggestion.prefill.cycle == .everyFourWeeks)
        #expect(suggestion.prefill.price == nil)
        #expect(suggestion.prefill.anchorDate == nil)
        #expect(suggestion.excerpt.contains("€9.99"))
        #expect(!suggestion.excerpt.contains("€29.99"))
    }

    @Test(arguments: [
        ("Contratto di abbonamento", "Abbonamento confermato", "Canone ordinario: 24,99 € ogni 4 settimane"),
        ("Contrat d’adhésion", "Adhésion confirmée", "Tarif normal : 24,99 € toutes les 4 semaines"),
        ("Lidmaatschapsovereenkomst", "Lidmaatschap bevestigd", "Standaardtarief: €24,99 elke 4 weken")
    ])
    func contractCanConfirmOrdinaryRate(subject: String, evidence: String, rate: String) throws {
        let suggestion = try #require(MailAnalysis.membershipSuggestion(
            in: ["Club: Fieldnotes Fitness\n\(evidence)\n\(rate)"],
            subject: subject, sender: "Billing <membership@example.test>", date: date
        ))
        #expect(suggestion.prefill.cycle == .everyFourWeeks)
        #expect(suggestion.prefill.price == Decimal(string: "24.99"))
        #expect(suggestion.prefill.currency == "EUR")
    }

    @Test func replacementCardAndUpgradeAreNotMembershipEvidence() async throws {
        let subjects = ["Your replacement membership card", "Upgrade your membership"]
        for subject in subjects {
            let message = BillingMessage(subject: subject, sender: "Gym <membership@example.test>",
                                         body: "Gym membership\n€20.00 replacement card\nPremium €29.99 every 4 weeks", source: "")
            #expect(try await MailAnalysis.findings(in: message, date: date, messageID: "test").isEmpty)
        }
    }

    @Test func aConfirmedContractMayStateACadenceWithoutAPrice() throws {
        let suggestion = try #require(MailAnalysis.membershipSuggestion(
            in: ["Club: Basic-Fit\nPlan: Comfort\nYour membership is confirmed.\nRenews every 4 weeks."],
            subject: "Your membership contract", sender: "Basic-Fit <membership@example.test>", date: date
        ))
        #expect(suggestion.prefill.name == "Basic-Fit")
        #expect(suggestion.excerpt.contains("Plan: Comfort"))
        #expect(suggestion.prefill.cycle == .everyFourWeeks)
        #expect(suggestion.prefill.price == nil)
    }

    @Test(arguments: ["Your membership has been cancelled.", "Your membership has expired."])
    func endedMembershipCannotUseTheWelcomeRule(status: String) async throws {
        let message = BillingMessage(subject: "Your membership contract", sender: "Gym <membership@example.test>",
                                     body: "Club: Gym\nMembership confirmation\nRenews every 4 weeks.\n\(status)", source: "")
        #expect(try await MailAnalysis.findings(in: message, date: date, messageID: "test").isEmpty)
    }

    @Test func FebruaryDatesDoNotEstablishAFourWeekCycle() throws {
        let facts = try #require(MailReceiptFacts.extract(in: """
            ChatGPT Plus
            Feb 1, 2026 – Mar 1, 2026
            EUR 20.00
            Amount paid EUR 20.00
            """, subject: "Your receipt", sender: "OpenAI", date: date))
        #expect(facts.cycle == .monthly)
    }
}
