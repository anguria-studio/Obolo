import Foundation
import Testing
@testable import OboloImport

struct MerchantResolverTests {
    @Test func sendersMapToTheirChannel() {
        #expect(MerchantResolver.channel(forSender: "PayPal <service@paypal.it>") == .payPal)
        #expect(MerchantResolver.channel(forSender: "service@intl.paypal.com") == .payPal)
        #expect(MerchantResolver.channel(forSender: "Google Play <googleplay-noreply@google.com>") == .googlePlay)
        #expect(MerchantResolver.channel(forSender: "Google <no-reply@accounts.google.com>") == .direct)
        #expect(MerchantResolver.channel(forSender: "Apple <no_reply@email.apple.com>") == .appStore)
        #expect(MerchantResolver.channel(forSender: "Acme Analytics <invoice+statements@stripe.com>") == .processor)
        #expect(MerchantResolver.channel(forSender: "Paddle <help@paddle.com>") == .processor)
        #expect(MerchantResolver.channel(forSender: "Netflix <info@account.netflix.com>") == .direct)
        #expect(MerchantResolver.channel(forSender: "not an address") == .direct)
    }

    @Test func intermediaryTableDrivesTheChannel() {
        let table = Dictionary(MerchantResolver.intermediarySenders.map { ($0.sender, $0.channel) }, uniquingKeysWith: { lhs, _ in lhs })
        for domain in ["paypal.com", "intl.paypal.com", "paypal.it", "paypal.fr", "paypal.co.uk"] { #expect(table[domain] == .payPal) }
        #expect(table["googleplay-noreply@google.com"] == .googlePlay)
        #expect(table["email.apple.com"] == .appStore)
        for domain in ["stripe.com", "paddle.com", "paddle.net", "fastspring.com", "lemonsqueezy.com", "gumroad.com",
                       "2checkout.com", "digitalriver.com"] { #expect(table[domain] == .processor) }
        for (sender, channel) in MerchantResolver.intermediarySenders {
            let address = sender.contains("@") ? sender : "receipts@mail." + sender
            #expect(MerchantResolver.channel(forSender: "Someone <\(address)>") == channel, "\(sender)")
        }
        #expect(MerchantResolver.channel(forSender: "other-noreply@google.com") == .direct)
        #expect(MerchantResolver.channel(forSender: "billing@notstripe.com") == .direct)
    }

    @Test func parsesFromHeaders() throws {
        let quoted = try #require(MerchantResolver.parseSender("\"Acme, Inc.\" <Billing@Mail.Acme.co.uk>"))
        #expect(quoted.name == "Acme, Inc.")
        #expect(quoted.address == "billing@mail.acme.co.uk")
        #expect(quoted.domain == "acme.co.uk")
        let bare = try #require(MerchantResolver.parseSender("receipts@email.grok.com"))
        #expect(bare.name == nil && bare.domain == "grok.com")
        let comment = try #require(MerchantResolver.parseSender("news@example.com (Example News)"))
        #expect(comment.name == "Example News" && comment.domain == "example.com")
        #expect(MerchantResolver.parseSender("Nobody") == nil)
        #expect(MerchantResolver.parseSender("Broken <a@b>") == nil)
    }

    @Test func spellingsOfOneMerchantResolveToOne() {
        let pairs: [(MerchantIdentity, MerchantIdentity)] = [
            (id("NETFLIX SERVICES ITALY SRL", "service@paypal.it"), id(nil, "Netflix <info@account.netflix.com>")),
            (id("Uber Payments BV", "service@paypal.it"), id("Uber BV", "Uber Receipts <noreply@uber.com>")),
            (id("Aruba Spa", "service@paypal.it"), id(nil, "assistenza@staff.aruba.it")),
            (id("Telecom Italia Spa", "service@paypal.it"), id(nil, "servizioclienti@telecomitalia.it")),
            (id("Anthropic, PBC", "service@paypal.it"), id(nil, "Anthropic <invoice@mail.anthropic.com>")),
            (id(nil, "Grok <noreply@email.grok.com>"), id("GROK", "receipts@stripe.com")),
            (id("Spotify AB", "service@paypal.it"), id(nil, "Spotify <no-reply@spotify.com>")),
            (id("Example Cloud GmbH", "service@paypal.it"), id("Example Cloud, Inc.", "billing@examplecloud.example")),
            (id("Acme S.p.A.", "service@paypal.it"), id("ACME SPA", "service@paypal.it")),
            (id("Widgets Ltd", "service@paypal.it"), id(nil, "Widgets Billing Team <billing@widgets.co.uk>")),
            (id(nil, "Studio Verdi <info@studioverdi.example>"), id(nil, "Dott. Anna Verdi <anna@studioverdi.example>")),
        ]
        for (lhs, rhs) in pairs {
            #expect(MerchantResolver.isSame(lhs, rhs), "\(lhs.name) / \(rhs.name)")
            #expect(MerchantResolver.isSame(rhs, lhs), "\(rhs.name) / \(lhs.name)")
        }
    }

    @Test func differentMerchantsStayApart() {
        let pairs: [(MerchantIdentity, MerchantIdentity)] = [
            (id("Blue Apron", "service@paypal.it"), id("Blue Bottle Coffee", "service@paypal.it")),
            (id("Delta Air Lines", "service@paypal.it"), id("Delta Dental", "service@paypal.it")),
            (id("Telecom Italia", "service@paypal.it"), id("Telecom Argentina", "service@paypal.it")),
            (id("Octopus Energy", "service@paypal.it"), id("Edison Energia", "service@paypal.it")),
            (id("Apple", "service@paypal.it"), id("Pineapple Studio", "service@paypal.it")),
            (id("EE", "service@paypal.it"), id("E.ON", "service@paypal.it")),
            (id("Studio Rossi", "service@paypal.it"), id("Studio Bianchi", "service@paypal.it")),
            (id("Mario Rossi", "service@paypal.it"), id("Rossi Srl", "service@paypal.it")),
            // Free mail never identifies a merchant, so two people writing from it stay apart.
            (id(nil, "Mario Rossi <mario.rossi@gmail.com>"), id(nil, "Luca Bianchi <luca.bianchi@gmail.com>")),
            (id(nil, "mario.rossi@gmail.com"), id(nil, "luca.bianchi@gmail.com")),
            // A shared sending platform is not the merchant.
            (id(nil, "Candle Corner <store@shopify.com>"), id(nil, "Bike Barn <store@shopify.com>")),
            // Generic words alone never join two merchants.
            (id("Cloud Services Ltd", "service@paypal.it"), id("Music Services Ltd", "service@paypal.it")),
            (id("Netflix", "service@paypal.it"), id(nil, "Netflix Fans Club <hello@netflixfans.example>")),
        ]
        for (lhs, rhs) in pairs {
            #expect(!MerchantResolver.isSame(lhs, rhs), "\(lhs.name) / \(rhs.name)")
        }
    }

    @Test func intermediaryIsNeverTheMerchant() {
        let unnamed = id(nil, "PayPal <service@paypal.it>")
        #expect(MerchantResolver.isUnknown(unnamed))
        #expect(unnamed.key.hasPrefix("via:"))
        #expect(!MerchantResolver.isSame(unnamed, unnamed))
        #expect(!MerchantResolver.isSame(unnamed, id(nil, "PayPal <service@paypal.com>")))
        #expect(MerchantResolver.intermediaryName(of: unnamed) == "PayPal")
        #expect(MerchantResolver.isUnknown(id("PayPal", "service@paypal.it")))
        #expect(MerchantResolver.isUnknown(id(nil, "Google Play <googleplay-noreply@google.com>")))
        #expect(MerchantResolver.isUnknown(id(nil, "Apple <no_reply@email.apple.com>")))
        #expect(MerchantResolver.isUnknown(id(nil, "Stripe <notifications@stripe.com>")))
        // A processor that sends under the merchant's name carries that name, not its own domain.
        let viaStripe = id(nil, "Acme Analytics via Stripe <invoice+statements@stripe.com>")
        #expect(!MerchantResolver.isUnknown(viaStripe))
        #expect(viaStripe.name == "Acme Analytics" && viaStripe.domain == nil)
        let named = id("Netflix", "service@paypal.it")
        #expect(named.domain == nil && named.key == "netflix")
    }

    @Test func keysAndDomainsAreNormalized() {
        let direct = id(nil, "Netflix <info@account.netflix.com>")
        #expect(direct.key == "netflix" && direct.domain == "netflix.com")
        let domainOnly = id(nil, "servizioclienti@telecomitalia.it")
        #expect(domainOnly.key == "telecomitalia" && domainOnly.domain == "telecomitalia.it")
        let noisy = id(nil, "No-Reply Billing <no-reply@billing.example-saas.com>")
        #expect(noisy.key == "examplesaas" && noisy.domain == "example-saas.com")
        let person = id(nil, "mario.rossi@gmail.com")
        #expect(person.domain == nil && person.key == "addr:mario.rossi@gmail.com")
        #expect(id("  ", "Netflix <info@netflix.com>").key == "netflix")
        #expect(id("Booking.com B.V.", "service@paypal.it").key == "booking")
    }

    @Test func displayNamePrefersTheReadableBrand() {
        #expect(MerchantResolver.displayName(among: ["NETFLIX SERVICES ITALY SRL", "Netflix"]) == "Netflix")
        #expect(MerchantResolver.displayName(among: ["Netflix", "NETFLIX SERVICES ITALY SRL"]) == "Netflix")
        #expect(MerchantResolver.displayName(among: ["Anthropic, PBC"]) == "Anthropic")
        #expect(MerchantResolver.displayName(among: ["aruba.it", "Aruba Spa"]) == "Aruba")
        #expect(MerchantResolver.displayName(among: ["Uber Payments BV", "Uber BV"]) == "Uber")
        #expect(MerchantResolver.displayName(among: ["NETFLIX SERVICES ITALY SRL"]) == "Netflix")
        #expect(MerchantResolver.displayName(among: ["TELECOM ITALIA SPA"]) == "Telecom Italia")
        #expect(MerchantResolver.displayName(among: ["OVH SAS"]) == "OVH")
        #expect(MerchantResolver.displayName(among: ["BASIC-FIT INTERNATIONAL BV"]) == "Basic-Fit")
        #expect(MerchantResolver.displayName(among: ["Good Morning Italia"]) == "Good Morning Italia")
    }

    private func id(_ name: String?, _ sender: String) -> MerchantIdentity {
        MerchantResolver.identity(named: name, sender: sender)
    }
}

struct MerchantCarrierTagTests {
    private func id(_ name: String?, _ sender: String) -> MerchantIdentity {
        MerchantResolver.identity(named: name, sender: sender)
    }

    @Test func platformTagNamesTheCarrier() {
        let tagged = id(nil, "Lorenzo Gallo [Billbook] <notifiche@billbook.example>")
        #expect(tagged.name == "Lorenzo Gallo" && tagged.domain == nil)
        #expect(MerchantResolver.isSame(tagged, id("Lorenzo Gallo", "service@paypal.it")))
        let via = id(nil, "Lorenzo Gallo via Billbook <notifiche@billbook.example>")
        #expect(via.name == "Lorenzo Gallo" && via.domain == nil && MerchantResolver.isSame(tagged, via))
        let leading = id(nil, "[Billbook] Lorenzo Gallo <notifiche@billbook.example>")
        #expect(leading.name == "Lorenzo Gallo" && leading.domain == nil)
        // The extractor may hand over the display name as the merchant name.
        let named = id("Lorenzo Gallo [Billbook]", "Lorenzo Gallo [Billbook] <notifiche@billbook.example>")
        #expect(named.name == "Lorenzo Gallo" && named.domain == nil)
        // Two people billing through one platform stay apart.
        #expect(!MerchantResolver.isSame(tagged, id(nil, "Sara Conti [Billbook] <notifiche@billbook.example>")))
    }

    @Test func ownDomainSurvivesATag() {
        let own = id(nil, "Orbit Radio [Support] <help@orbitradio.example>")
        #expect(own.name == "Orbit Radio" && own.domain == "orbitradio.example")
        let noise = id(nil, "Acme Tools (Billing) <billing@acmetoolsco.example>")
        #expect(noise.domain == "acmetoolsco.example")
        #expect(id(nil, "Netflix <info@account.netflix.com>").domain == "netflix.com")
    }

    @Test func readableNamesNeverKeepBrackets() {
        #expect(MerchantResolver.readable("Lorenzo Gallo [Billbook]") == "Lorenzo Gallo")
        #expect(MerchantResolver.displayName(among: ["Lorenzo Gallo Billbook]"]) == "Lorenzo Gallo Billbook")
        #expect(MerchantResolver.displayName(among: ["Lorenzo Gallo (Billbook"]) == "Lorenzo Gallo")
    }

    @Test func appleFirstPartyServicesGetDomainsWhileAppStoreAppsStayDomainless() {
        let appleSender = "Apple <no_reply@email.apple.com>"
        #expect(id("iCloud+", appleSender).domain == "icloud.com")
        #expect(id("Apple One", appleSender).domain == "apple.com")
        #expect(id("Apple Music", appleSender).domain == "apple.com")
        #expect(id("Apple TV+", appleSender).domain == "apple.com")
        #expect(id("Calorix", appleSender).domain == nil)
        #expect(MerchantResolver.isUnknown(id(nil, appleSender)))
    }

    @Test func brandAliasesUnifyBillingCompanyAndConsumerProductNames() {
        let openAIMail = id(nil, "OpenAI <invoice+statements@openai.com>")
        let chatGPTCSV = MerchantIdentity(name: "ChatGPT", key: "chatgpt", domain: "chatgpt.com")
        let codexCSV = MerchantIdentity(name: "Codex", key: "codex", domain: nil)
        #expect(MerchantResolver.isSame(openAIMail, chatGPTCSV))
        #expect(MerchantResolver.isSame(openAIMail, codexCSV))
        #expect(MerchantResolver.isSame(chatGPTCSV, codexCSV))

        let anthropicMail = id(nil, "Anthropic, PBC <invoice+statements@mail.anthropic.com>")
        let claudeCSV = MerchantIdentity(name: "Claude", key: "claude", domain: "claude.ai")
        let claudeProCSV = MerchantIdentity(name: "Claude Pro", key: "claudepro", domain: nil)
        #expect(MerchantResolver.isSame(anthropicMail, claudeCSV))
        #expect(MerchantResolver.isSame(anthropicMail, claudeProCSV))

        let anysphere = MerchantIdentity(name: "Anysphere", key: "anysphere", domain: nil)
        let cursor = MerchantIdentity(name: "Cursor", key: "cursor", domain: "cursor.com")
        #expect(MerchantResolver.isSame(anysphere, cursor))

        let agilebits = MerchantIdentity(name: "AgileBits", key: "agilebits", domain: nil)
        let onePass = MerchantIdentity(name: "1Password", key: "1password", domain: "1password.com")
        #expect(MerchantResolver.isSame(agilebits, onePass))

        // Unrelated names containing "Max" must not falsely alias to HBO Max.
        let maxStore = MerchantIdentity(name: "Max Store", key: "maxstore", domain: nil)
        let hboMax = MerchantIdentity(name: "HBO Max", key: "hbomax", domain: "hbomax.com")
        #expect(!MerchantResolver.isSame(maxStore, hboMax))
    }
}
