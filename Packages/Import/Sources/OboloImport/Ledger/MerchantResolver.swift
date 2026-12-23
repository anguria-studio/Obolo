import Foundation

/// Turns the names and senders found in mail into merchant identities.
///
/// A key is the merchant's name reduced to its distinctive words: case, accents, legal
/// forms ("SRL", "Inc"), sender noise ("no-reply", "Billing") and trailing descriptors
/// ("Services Italy", "Payments") removed, the rest joined without spaces. A sender
/// domain contributes its registrable label ("mail.anthropic.com" → "anthropic"), so a
/// company name and its domain meet when the name's words spell the label. Payment
/// intermediaries never become the merchant: with no merchant named they produce a
/// `via:` key that `isSame` never matches, and the ledger groups such evidence by product.
enum MerchantResolver {
    /// The channel a From header implies: PayPal, Google Play, the App Store, another
    /// payment intermediary (Stripe, Paddle and similar), or a merchant writing directly.
    static func channel(forSender sender: String) -> MailEvidence.Channel {
        parseSender(sender).flatMap(intermediary)?.channel ?? .direct
    }

    /// Identity for a merchant named in a message. With a nil or empty name the
    /// sender's display name and domain are used.
    ///
    /// A display name carrying a platform tag ("Anna Neri [Platform]", "Anna Neri via
    /// Platform") names the carrier, not the merchant: the tag is dropped from the name, and
    /// the sender domain, which then belongs to the platform, identifies the merchant only
    /// when the remaining name spells it.
    static func identity(named name: String?, sender: String) -> MerchantIdentity {
        var parsed = parseSender(sender)
        let via = parsed.flatMap(intermediary)
        var carried = false
        if let display = parsed?.name {
            let split = carrierSplit(display)
            if let tag = split.tag {
                // A tag of sender noise ("[Billing]") is not a carrier.
                carried = !tokens(tag).core.isEmpty
                parsed?.name = split.name
            }
        }
        var domain = via == nil ? parsed.flatMap { merchantDomain($0.domain) } : nil
        if carried, let current = domain {
            let label = compact(label(of: current))
            let words = tokens((clean(name).map { carrierSplit($0).name }) ?? parsed?.name ?? "")
            if label != words.full.joined() && label != words.core.joined() { domain = nil }
        }
        if let name = clean(name).map({ carrierSplit($0).name }) {
            let resolvedDomain = domain ?? (via?.channel == .appStore ? appleServiceDomain(for: name) : nil)
            if let identity = named(name, domain: resolvedDomain), identity.key != via?.key {
                return identity
            }
        }
        if let via {
            // Processors often send as "Merchant <receipts@processor>" or "Merchant via Processor".
            if let display = parsed?.name.map(withoutVia), let identity = named(display, domain: nil),
               identity.key != via.key, !intermediaryKeys.contains(identity.key) {
                return identity
            }
            return MerchantIdentity(name: "Unknown merchant via " + via.name, key: unknownPrefix + via.key, domain: nil)
        }
        if let display = parsed?.name.map(withoutVia), let identity = named(display, domain: domain) {
            return identity
        }
        if let domain { return MerchantIdentity(name: domain, key: compact(label(of: domain)), domain: domain) }
        if carried, let display = parsed?.name, !display.isEmpty {
            return MerchantIdentity(name: display, key: "raw:" + display.lowercased(), domain: nil)
        }
        if let parsed { return MerchantIdentity(name: parsed.address, key: "addr:" + parsed.address, domain: nil) }
        let raw = sender.trimmingCharacters(in: .whitespacesAndNewlines)
        return named(raw, domain: nil) ?? MerchantIdentity(name: raw, key: "raw:" + raw.lowercased(), domain: nil)
    }

    /// True when two identities are the same merchant under different spellings.
    /// An unknown merchant behind an intermediary is never the same as anything.
    static func isSame(_ lhs: MerchantIdentity, _ rhs: MerchantIdentity) -> Bool {
        Profile(lhs).matches(Profile(rhs))
    }

    /// Display name, address and registrable domain of a From header such as `Name <user@host>`.
    static func parseSender(_ sender: String) -> (name: String?, address: String, domain: String)? {
        let text = sender.trimmingCharacters(in: .whitespacesAndNewlines)
        var name: Substring = ""
        var address = Substring(text)
        if let open = text.lastIndex(of: "<"), let close = text[open...].firstIndex(of: ">") {
            address = text[text.index(after: open)..<close]
            name = text[..<open]
        } else if let open = text.firstIndex(of: "("), let close = text[open...].lastIndex(of: ")") {
            address = text[..<open]
            name = text[text.index(after: open)..<close]
        }
        let mail = address.trimmingCharacters(in: .whitespaces).lowercased()
        let parts = mail.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, parts[1].contains("."),
              !mail.contains(where: \.isWhitespace) else { return nil }
        let display = name.trimmingCharacters(in: CharacterSet(charactersIn: "\"' ").union(.whitespaces))
        return (display.isEmpty || display.lowercased() == mail ? nil : display, mail, registrableDomain(String(parts[1])))
    }

    // MARK: Ledger support

    static let unknownPrefix = "via:"

    static func isUnknown(_ identity: MerchantIdentity) -> Bool { identity.key.hasPrefix(unknownPrefix) }

    /// A receipt needs an actual merchant. Files have no sender to fall back to.
    static func isNamed(_ identity: MerchantIdentity) -> Bool {
        !isUnknown(identity) && !identity.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// "PayPal" for an unknown merchant's key `via:paypal`.
    static func intermediaryName(of identity: MerchantIdentity) -> String? {
        guard isUnknown(identity) else { return nil }
        let key = String(identity.key.dropFirst(unknownPrefix.count).prefix { $0 != "|" })
        return intermediaries.first { $0.key == key }?.name ?? key
    }

    /// Distinctive words of a merchant or product name, for comparing labels.
    static func words(_ text: String) -> [String] { tokens(text).full }

    /// Picks the most readable name of one merchant and strips its legal form:
    /// "Netflix" over "NETFLIX SERVICES ITALY SRL", a company name over a domain.
    static func displayName(among names: [String], cleaning: Bool = true) -> String {
        let best = Set(names).min { lhs, rhs in
            let left = readability(lhs), right = readability(rhs)
            return left != right ? left.lexicographicallyPrecedes(right) : lhs < rhs
        } ?? ""
        return cleaning ? readable(best) : best
    }

    /// The name a person recognises: legal forms and sender noise removed, and for a
    /// legal-entity spelling the trailing descriptors too, unless only a generic word
    /// would remain ("TELECOM ITALIA SPA" → "Telecom Italia"). A name in capitals is
    /// title-cased; words of up to three letters stay as acronyms.
    static func readable(_ name: String) -> String {
        let name = carrierSplit(name).name.filter { !"[]{}<>«»".contains($0) }
        let words = name.split(whereSeparator: \.isWhitespace).map(String.init)
        func norm(_ word: String) -> String {
            compact(word.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX")))
        }
        let legalEntity = words.indices.contains { $0 > 0 && legalSuffixes.contains(norm(words[$0])) }
        var kept = words.enumerated().filter { index, word in
            let value = norm(word)
            return !value.isEmpty && !(index > 0 && legalSuffixes.contains(value)) && (value == "the" || !noiseWords.contains(value))
        }.map(\.element)
        if legalEntity {
            while kept.count > 1, let last = kept.last, weakTail.contains(norm(last)) {
                let shorter = Array(kept.dropLast())
                if shorter.count == 1 && (genericWords.contains(norm(shorter[0])) || norm(shorter[0]).count < 3) { break }
                if let end = shorter.last, connectors.contains(norm(end)) { break }
                kept = shorter
            }
        }
        var text = kept.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " ,.-;:"))
        if !text.contains(where: \.isLowercase) {
            text = text.split(separator: " ", omittingEmptySubsequences: false).map { word in
                word.filter(\.isLetter).count <= 3 ? String(word) : word.split(separator: "-", omittingEmptySubsequences: false)
                    .map { $0.prefix(1).uppercased() + $0.dropFirst().lowercased() }.joined(separator: "-")
            }.joined(separator: " ")
        }
        return text.isEmpty ? name : text
    }

    /// Precomputed comparison form, so the ledger can union many identities cheaply.
    struct Profile: Sendable {
        let identity: MerchantIdentity
        let full: String
        let core: String
        let label: String?
        let brandAlias: String?

        init(_ identity: MerchantIdentity) {
            self.identity = identity
            let words = MerchantResolver.tokens(identity.name)
            full = words.full.joined()
            core = words.core.joined()
            label = identity.domain.map { MerchantResolver.compact(MerchantResolver.label(of: $0)) }
            brandAlias = MerchantResolver.canonicalBrand(words: words, domain: identity.domain)
        }

        var isUnknown: Bool { MerchantResolver.isUnknown(identity) }

        func matches(_ other: Profile) -> Bool {
            guard !isUnknown, !other.isUnknown else { return false }
            if identity.key == other.identity.key { return !identity.key.isEmpty }
            if let domain = identity.domain, domain == other.identity.domain { return true }
            if let alias = brandAlias, alias == other.brandAlias { return true }
            return spells(other) || other.spells(self)
        }

        /// The other merchant's name spells this sender domain: "Telecom Italia" and telecomitalia.it.
        private func spells(_ other: Profile) -> Bool {
            guard let label, label.count >= 3 else { return false }
            return label == other.full || label == other.core
        }
    }

    /// 1-to-1 billing-company ↔ consumer-product brand equivalences where a merchant bills under
    /// its corporate name on one source (e.g. Stripe/email: "OpenAI", "Anthropic") and under its
    /// consumer product name on another (e.g. bank statement / catalog: "ChatGPT", "Codex", "Claude").
    private static let brandAliases: [String: String] = [
        "openai": "openai",
        "chatgpt": "openai",
        "codex": "openai",
        "anthropic": "anthropic",
        "claude": "anthropic",
        "xai": "xai",
        "grok": "xai",
        "grokbot": "xai",
        "spacexsi": "xai",
        "spacexai": "xai",
        "anysphere": "cursor",
        "cursor": "cursor",
        "agilebits": "1password",
        "1password": "1password",
        "gsuite": "googleworkspace",
        "googleworkspace": "googleworkspace",
        "office365": "microsoft365",
        "microsoft365": "microsoft365",
        "hbomax": "max",
    ]

    private static let domainBrandAliases: [String: String] = [
        "openai.com": "openai",
        "chatgpt.com": "openai",
        "anthropic.com": "anthropic",
        "claude.ai": "anthropic",
        "x.ai": "xai",
        "grok.com": "xai",
        "anysphere.inc": "cursor",
        "cursor.com": "cursor",
        "cursor.sh": "cursor",
        "agilebits.com": "1password",
        "1password.com": "1password",
        "twitter.com": "twitter",
        "x.com": "twitter",
        "hbomax.com": "max",
        "max.com": "max",
    ]

    private static func canonicalBrand(words: (full: [String], core: [String]), domain: String?) -> String? {
        if let domain = domain?.lowercased(), let mapped = domainBrandAliases[domain] {
            return mapped
        }
        let full = words.full.joined()
        if let mapped = brandAliases[full] { return mapped }
        let core = words.core.joined()
        if let mapped = brandAliases[core] { return mapped }
        if let first = words.full.first, let mapped = brandAliases[first] {
            return mapped
        }
        return nil
    }

    // MARK: Normalization

    private static func named(_ name: String, domain: String?) -> MerchantIdentity? {
        let words = tokens(name)
        let key = words.core.joined()
        guard key.count >= 2 || (key.count == 1 && words.full.count == 1) else { return nil }
        return MerchantIdentity(name: name, key: key, domain: domain)
    }

    /// `full` drops noise words and legal forms; `core` also drops trailing descriptors
    /// unless only a generic word would remain ("Telecom Italia" keeps both words).
    static func tokens(_ text: String) -> (full: [String], core: [String]) {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "&", with: " ")
        var words = [String]()
        for piece in folded.split(whereSeparator: { $0.isWhitespace || ",;:()[]{}|/\\\"'’«»<>+!?*#".contains($0) }) {
            let piece = String(piece).trimmingCharacters(in: CharacterSet(charactersIn: ".-_"))
            if piece.contains("@") { continue }
            if isDomainLike(piece) {
                words.append(compact(label(of: registrableDomain(piece))))
                continue
            }
            let joined = piece.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: "-", with: "")
                .replacingOccurrences(of: "_", with: "")
            words += joined.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        }
        words = mergingInitials(words)
        var full = [String]()
        for (index, word) in words.enumerated() where !noiseWords.contains(word) {
            if index > 0 || !full.isEmpty, legalSuffixes.contains(word) { continue }
            full.append(word)
        }
        var core = full
        while core.count > 1, let last = core.last, weakTail.contains(last) {
            let shorter = Array(core.dropLast())
            if shorter.count == 1 && (genericWords.contains(shorter[0]) || shorter[0].count < 3) { break }
            if let end = shorter.last, connectors.contains(end) { break }
            core = shorter
        }
        return (full, core)
    }

    /// "S.p.A." arrives as "spa", but "S. p. A." as three letters: join runs of single letters.
    private static func mergingInitials(_ words: [String]) -> [String] {
        var result = [String]()
        var run = ""
        for word in words {
            if word.count == 1, word.first?.isLetter == true { run += word; continue }
            if !run.isEmpty { result.append(run); run = "" }
            result.append(word)
        }
        if !run.isEmpty { result.append(run) }
        return result
    }

    /// A name that is only a domain ("polinord.example").
    static func isDomainName(_ name: String) -> Bool { !name.contains(" ") && isDomainLike(name) }

    private static func isDomainLike(_ piece: String) -> Bool {
        let parts = piece.lowercased().split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2, let tld = parts.last, (2...6).contains(tld.count), tld.allSatisfy(\.isLetter),
              parts.allSatisfy({ !$0.isEmpty }) else { return false }
        return parts.dropLast().contains { $0.count >= 2 }
    }

    static func compact(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }

    private static func clean(_ name: String?) -> String? {
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        return name
    }

    /// Splits a platform tag off a display name: a bracketed segment at either end
    /// ("Anna Neri [Platform]", "[Platform] Anna Neri", "Anna Neri (Platform"), or a
    /// "via"/"through" clause. Without such a shape the name is returned whole.
    static func carrierSplit(_ display: String) -> (name: String, tag: String?) {
        let text = display.trimmingCharacters(in: .whitespacesAndNewlines)
        let openers: [Character: Character] = ["[": "]", "(": ")", "{": "}", "«": "»", "<": ">"]
        let trim = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "-–—|,;:"))
        func result(_ name: Substring, _ tag: Substring) -> (String, String?)? {
            let name = name.trimmingCharacters(in: trim), tag = tag.trimmingCharacters(in: trim)
            guard name.contains(where: \.isLetter), tag.contains(where: \.isLetter) else { return nil }
            return (name, tag)
        }
        // Trailing tag, closed or cut off.
        if let open = text.lastIndex(where: { openers[$0] != nil }), open > text.startIndex {
            let close = openers[text[open]]!
            let rest = text[text.index(after: open)...]
            if !rest.contains(where: { openers[$0] != nil }), rest.firstIndex(of: close).map({ text.index(after: $0) == text.endIndex }) ?? true,
               let split = result(text[..<open], rest.filter { $0 != close }[...]) {
                return split
            }
        }
        // Leading tag.
        if let first = text.first, let close = openers[first], let end = text.firstIndex(of: close),
           let split = result(text[text.index(after: end)...], text[text.index(after: text.startIndex)..<end]) {
            return split
        }
        let bare = withoutVia(text)
        if bare != text, let split = result(bare[...], text.dropFirst(bare.count)) { return split }
        return (text, nil)
    }

    private static func withoutVia(_ display: String) -> String {
        for marker in [" via ", " (via ", " through ", " tramite "] {
            if let range = display.range(of: marker, options: .caseInsensitive) { return String(display[..<range.lowerBound]) }
        }
        return display
    }

    private static func readability(_ name: String) -> [Int] {
        let letters = name.filter(\.isLetter)
        let shouting = letters.count > 3 && letters == letters.uppercased() ? 1 : 0
        let domain = !name.contains(" ") && isDomainLike(name) ? 1 : 0
        let words = name.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let filler = words.filter { legalSuffixes.contains($0) || weakTail.contains($0) || noiseWords.contains($0) }.count
        return [domain, shouting, filler, name.count]
    }

    // MARK: Domains

    static func registrableDomain(_ host: String) -> String {
        let labels = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")).split(separator: ".")
        guard labels.count > 2 else { return labels.joined(separator: ".") }
        let lastTwo = labels.suffix(2).joined(separator: ".")
        return labels.suffix(multiPartSuffixes.contains(lastTwo) ? 3 : 2).joined(separator: ".")
    }

    static func label(of domain: String) -> String {
        String(domain.split(separator: ".").first ?? "")
    }

    /// A sender domain that identifies a merchant: not free mail, not a shared sending platform.
    private static func merchantDomain(_ domain: String) -> String? {
        let name = label(of: domain)
        if freeMailDomains.contains(domain) || freeMailLabels.contains(name) || sharedSenderDomains.contains(domain) { return nil }
        return domain
    }

    private struct Intermediary { let key: String; let name: String; let channel: MailEvidence.Channel }

    /// Senders that bill on behalf of others: an exact address, or a domain matched
    /// together with its subdomains. The Gmail queries and `channel(forSender:)` share it.
    static let intermediarySenders: [(sender: String, channel: MailEvidence.Channel)] = [
        ("paypal.com", .payPal), ("intl.paypal.com", .payPal), ("paypal.it", .payPal), ("paypal.fr", .payPal),
        ("paypal.co.uk", .payPal), ("paypal.de", .payPal), ("paypal.es", .payPal), ("paypal.nl", .payPal),
        ("paypal.pt", .payPal), ("paypal.com.br", .payPal),
        ("googleplay-noreply@google.com", .googlePlay),
        ("email.apple.com", .appStore),
        ("stripe.com", .processor), ("paddle.com", .processor), ("paddle.net", .processor), ("fastspring.com", .processor),
        ("lemonsqueezy.com", .processor), ("gumroad.com", .processor), ("2checkout.com", .processor), ("2co.com", .processor),
        ("digitalriver.com", .processor), ("chargebee.com", .processor), ("recurly.com", .processor),
        ("cleverbridge.com", .processor),
    ]

    private static func intermediary(_ sender: (name: String?, address: String, domain: String)) -> Intermediary? {
        let host = String(sender.address.split(separator: "@").last ?? "")
        guard let entry = intermediarySenders.first(where: { entry in
            entry.sender.contains("@") ? entry.sender == sender.address : host == entry.sender || host.hasSuffix("." + entry.sender)
        }) else { return nil }
        switch entry.channel {
        case .payPal: return intermediaries[0]
        case .googlePlay: return intermediaries[1]
        case .appStore: return intermediaries[2]
        case .processor, .direct:
            let key = compact(label(of: registrableDomain(entry.sender)))
            return Intermediary(key: key, name: processorNames[key] ?? key, channel: .processor)
        }
    }

    private static let intermediaries: [Intermediary] = [
        Intermediary(key: "paypal", name: "PayPal", channel: .payPal),
        Intermediary(key: "googleplay", name: "Google Play", channel: .googlePlay),
        Intermediary(key: "appstore", name: "the App Store", channel: .appStore),
    ] + processorNames.sorted { $0.key < $1.key }.map { Intermediary(key: $0.key, name: $0.value, channel: .processor) }

    private static let intermediaryKeys = Set(intermediaries.map(\.key) + ["paypal", "googleplay", "appstore", "apple", "itunes"])

    private static let processorNames = [
        "stripe": "Stripe", "paddle": "Paddle", "fastspring": "FastSpring", "lemonsqueezy": "Lemon Squeezy",
        "gumroad": "Gumroad", "2checkout": "2Checkout", "2co": "2Checkout", "digitalriver": "Digital River",
        "chargebee": "Chargebee", "recurly": "Recurly", "cleverbridge": "Cleverbridge",
    ]

    /// First-party Apple services billed through `email.apple.com`: unlike third-party App Store
    /// apps, these belong to Apple itself and have a real domain for websites and logo fetching.
    private static func appleServiceDomain(for name: String) -> String? {
        let key = compact(name)
        if key.hasPrefix("icloud") { return "icloud.com" }
        let appleKeys: Set<String> = [
            "appleone", "applemusic", "appletv", "applearcade", "applenews", "applefitness", "applecare",
        ]
        return appleKeys.contains(key) ? "apple.com" : nil
    }

    private static let multiPartSuffixes: Set<String> = [
        "co.uk", "org.uk", "ac.uk", "gov.uk", "me.uk", "ltd.uk", "plc.uk", "net.uk", "com.au", "net.au", "org.au",
        "co.nz", "org.nz", "co.jp", "ne.jp", "or.jp", "co.kr", "com.br", "com.mx", "com.ar", "com.co", "com.tr",
        "com.cn", "com.hk", "com.sg", "com.tw", "com.my", "com.ph", "co.in", "net.in", "co.id", "co.il", "co.za",
        "com.ua", "co.th", "com.pl", "gv.at", "co.at", "or.at", "com.es", "com.pt", "com.gr", "com.cy", "com.mt",
    ]

    private static let freeMailDomains: Set<String> = [
        "gmail.com", "googlemail.com", "outlook.com", "hotmail.com", "live.com", "msn.com", "icloud.com", "me.com",
        "mac.com", "aol.com", "proton.me", "protonmail.com", "pm.me", "ymail.com", "mail.com", "gmx.net", "gmx.com",
        "web.de", "t-online.de", "libero.it", "virgilio.it", "tiscali.it", "alice.it", "tin.it", "inwind.it",
        "laposte.net", "yandex.ru", "mail.ru", "qq.com", "163.com", "126.com", "fastmail.com", "hey.com",
        "tutanota.com", "tuta.io", "zohomail.com", "pec.it", "legalmail.it",
    ]

    /// Free-mail brands that use one label across country domains (hotmail.it, yahoo.co.uk).
    private static let freeMailLabels: Set<String> = ["gmail", "hotmail", "outlook", "yahoo", "live", "gmx", "yandex"]

    /// Platforms that send for many unrelated merchants from one domain.
    private static let sharedSenderDomains: Set<String> = [
        "sendgrid.net", "amazonses.com", "mailgun.org", "mailgun.net", "mcsv.net", "mcdlv.net", "rsgsv.net",
        "mailchimpapp.net", "sparkpostmail.com", "exacttarget.com", "mktomail.com", "hubspotemail.net",
        "hs-email.net", "zendesk.com", "freshdesk.com", "intercom-mail.com", "helpscout.net", "substack.com",
        "shopify.com", "myshopify.com", "wixemails.com", "squarespace-mail.com", "mailerlite.com",
        "sendinblue.com", "brevo.com", "klaviyomail.com", "constantcontact.com", "campaign-archive.com",
    ]

    static let legalSuffixes: Set<String> = [
        "inc", "incorporated", "llc", "llp", "lp", "ltd", "limited", "plc", "pbc", "corp", "corporation", "co", "company",
        "gmbh", "mbh", "ag", "kg", "ohg", "ug", "ev", "bv", "nv", "sa", "sas", "sasu", "sarl", "eurl", "srl", "srls",
        "spa", "sapa", "snc", "sca", "lda", "ltda", "ab", "oy", "oyj", "as", "asa", "aps", "pty", "pte", "kk", "sl", "slu",
        "sau", "se", "sro", "zoo", "spzoo", "kft", "bvba", "cv", "gk", "ou", "ehf", "doo", "ad", "sc", "scarl", "scrl",
    ]

    private static let noiseWords: Set<String> = [
        "noreply", "donotreply", "reply", "billing", "billings", "support", "team", "help", "helpdesk", "info",
        "news", "newsletter", "notifications", "notification", "notify", "alerts", "alert", "account", "accounts",
        "receipts", "receipt", "invoice", "invoices", "invoicing", "payment", "payments", "hello",
        "customer", "customers", "care", "service", "services", "the", "via", "from", "your", "and", "dr", "dott",
        "dottssa", "prof", "mr", "mrs", "ms", "sig", "sigra", "assistenza", "clienti", "servizio", "fatturazione",
        "amministrazione", "contabilita", "orders", "order", "updates",
    ]

    private static let weakTail: Set<String> = [
        "italy", "italia", "italiana", "italiane", "uk", "us", "usa", "eu", "europe", "europa", "emea", "international",
        "intl", "global", "worldwide", "ireland", "germany", "deutschland", "france", "spain", "espana", "netherlands",
        "nederland", "switzerland", "schweiz", "suisse", "luxembourg", "sweden", "sverige", "austria", "belgium",
        "portugal", "poland", "japan", "canada", "australia", "india", "holdings", "holding", "group", "distribution",
        "operations", "technologies", "technology", "digital", "interactive", "entertainment", "commerce", "ecommerce",
        "marketplace", "labs", "networks", "platforms", "software", "online",
    ]

    private static let connectors: Set<String> = ["of", "de", "di", "du", "da", "la", "le", "del", "della", "von", "van"]

    private static let genericWords: Set<String> = [
        "telecom", "energy", "energia", "gas", "power", "insurance", "assicurazioni", "bank", "banca", "mobile",
        "music", "cloud", "media", "web", "net", "tech", "health", "studio", "design", "games", "sport", "sports",
        "market", "food", "home", "auto", "travel", "water", "fitness", "club", "press", "radio", "tv", "video",
        "data", "hosting", "pay", "apps", "app", "solutions", "systems", "my", "one", "plus", "pro", "prime",
    ]
}
