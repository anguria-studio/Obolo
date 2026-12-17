import Foundation
import OboloCore

/// Obolo's own list of well-known services (`Services.json`, bundled with the app): a name,
/// the seeded category it belongs in, its website and, for most, the page where it is
/// managed or cancelled. Its order is the ranking: earlier services come first in the Name
/// field's suggestions and are fetched first by the logo prefetch.
///
/// Everything here is pure: the New subscription sheet, Import and the logo prefetch ask
/// it, and the tests check it with no view or network involved.
public struct ServiceCatalog: Sendable {
    public struct Service: Equatable, Hashable, Sendable, Decodable {
        public let name: String
        /// One of the seeded category names; `categoryID(for:in:)` finds the user's own.
        public let category: String
        /// The domain, normalised as a stored row's (`Subscription.normalizedDomain`).
        public let website: String
        public let manageURL: String?

        public init(name: String, category: String, website: String, manageURL: String? = nil) {
            self.name = name
            self.category = category
            self.website = Subscription.normalizedDomain(website) ?? website
            self.manageURL = manageURL
        }

        private enum CodingKeys: String, CodingKey { case name, category, website, manageURL }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.init(name: try container.decode(String.self, forKey: .name),
                      category: try container.decode(String.self, forKey: .category),
                      website: try container.decode(String.self, forKey: .website),
                      manageURL: try container.decodeIfPresent(String.self, forKey: .manageURL))
        }
    }

    /// One row of the Name field's suggestions: the service, and its name split around the
    /// part that matched what was typed, in the service's own spelling.
    public struct Suggestion: Equatable, Sendable {
        public let service: Service
        public let before: String
        public let match: String
        public let after: String

        public init(service: Service, before: String, match: String, after: String) {
            self.service = service
            self.before = before
            self.match = match
            self.after = after
        }
    }

    public let services: [Service]

    // Precomputed O(1) lookup indexes built once at init so reconciling thousands of CSV
    // statement rows or Import result rows takes microseconds instead of scanning every service.
    private let byExactName: [String: Service]
    private let byWebsite: [String: [Service]]
    private let byRoot: [String: [Service]]
    private let byBrandKey: [String: [Service]]
    private let foldedNames: [(folded: String, service: Service)]

    public init(services: [Service]) {
        self.services = services
        var exact: [String: Service] = [:]
        var websites: [String: [Service]] = [:]
        var roots: [String: [Service]] = [:]
        var brands: [String: [Service]] = [:]
        var folded: [(String, Service)] = []
        exact.reserveCapacity(services.count)
        folded.reserveCapacity(services.count)
        for service in services {
            let foldedName = Self.folded(service.name).text
            folded.append((foldedName, service))
            if exact[foldedName] == nil { exact[foldedName] = service }
            websites[service.website, default: []].append(service)
            roots[Self.registrableRoot(of: service.website), default: []].append(service)
            for key in Self.serviceBrandKeys(service) {
                brands[key, default: []].append(service)
            }
        }
        self.byExactName = exact
        self.byWebsite = websites
        self.byRoot = roots
        self.byBrandKey = brands
        self.foldedNames = folded
    }

    /// The list decoded from `data`; nothing when it is missing or cannot be read, so a
    /// broken file costs the suggestions and never the app.
    public init(data: Data?) {
        let decoded = data.flatMap { try? JSONDecoder().decode([Service].self, from: $0) } ?? []
        self.init(services: decoded)
    }

    /// The list bundled with `OboloImport` (`Services.json`), read once.
    public static let bundled: ServiceCatalog = {
        let url = Bundle.module.url(forResource: "Services", withExtension: "json")
        return ServiceCatalog(data: url.flatMap { try? Data(contentsOf: $0) })
    }()

    /// Suggestions start at two characters.
    public static let minimumTyped = 2
    public static let maximumSuggestions = 5

    // MARK: Suggestions

    /// The services whose name starts with what was typed, then those with a word that
    /// does ("Dr" finds Dropbox and Google Drive), each in list order, at most five. Case
    /// and accents do not count. Nothing below two characters, when nothing matches, or
    /// when the typed name already is a service's name.
    public func suggestions(for typed: String) -> [Suggestion] {
        let query = Self.folded(typed.trimmingCharacters(in: .whitespacesAndNewlines))
        guard query.text.count >= Self.minimumTyped else { return [] }
        if services.contains(where: { Self.folded($0.name).text == query.text }) { return [] }
        var atStart: [Suggestion] = []
        var atWord: [Suggestion] = []
        for service in services {
            let name = Self.folded(service.name)
            guard let offset = Self.matchOffset(of: query.text, in: name.text) else { continue }
            let suggestion = Self.split(service, folded: name, at: offset, length: query.text.count)
            if offset == 0 { atStart.append(suggestion) } else { atWord.append(suggestion) }
        }
        return Array((atStart + atWord).prefix(Self.maximumSuggestions))
    }

    /// The service called exactly `name` (case and accents aside).
    public func service(named name: String) -> Service? {
        let target = Self.folded(name.trimmingCharacters(in: .whitespacesAndNewlines)).text
        guard !target.isEmpty else { return nil }
        return byExactName[target]
    }

    /// The service an Import suggestion is: exact product/name match first, else an unshared
    /// website, else a unique brand-stem or domain-label match (e.g. "Spotify" → "Spotify Premium",
    /// "Iliad" → "Iliad Italia", "OpenAI" → "ChatGPT"). Ambiguous multi-service brands (such as
    /// "Apple", "GitHub", "Google", "Vodafone") return nil so Obolo never guesses the wrong plan.
    public func service(forDomain domain: String?, name: String, product: String? = nil) -> Service? {
        if let product, let match = serviceMatchingProduct(product) { return match }
        if let named = service(named: name) { return named }
        if let domain = Subscription.normalizedDomain(domain) {
            if let exact = byWebsite[domain] {
                return exact.count == 1 ? exact[0] : nil
            }
            let root = Self.registrableRoot(of: domain)
            if let byRootMatches = byRoot[root], byRootMatches.count == 1 {
                return byRootMatches[0]
            }
        }
        let stemMatches = servicesMatchingBrand(name)
        return stemMatches.count == 1 ? stemMatches[0] : nil
    }

    /// Single-pass lookup returning both the uniquely matched `Service` (if any) and the
    /// resolved logo/website domain (including shared root domains for multi-service brands
    /// such as "Apple" → "apple.com").
    public func reconcile(name: String, product: String? = nil, existingDomain: String? = nil) -> (service: Service?, domain: String?) {
        let normalizedExisting = Subscription.normalizedDomain(existingDomain)
        let matched = service(forDomain: normalizedExisting, name: name, product: product)
        if let normalizedExisting {
            return (matched, normalizedExisting)
        }
        if let matched {
            return (matched, matched.website)
        }
        let brandMatches = servicesMatchingBrand(name)
        guard !brandMatches.isEmpty else { return (nil, nil) }
        let roots = Set(brandMatches.map { Self.registrableRoot(of: $0.website) })
        if roots.count == 1, let only = roots.first { return (nil, only) }
        let target = Self.compactKey(name)
        let matchingRoots = roots.filter { Self.domainLabel(of: $0) == target }
        return (nil, matchingRoots.count == 1 ? matchingRoots.first : nil)
    }

    /// The website a merchant's logo and prefill can use: `existingDomain` when already known,
    /// else a uniquely matched service's website, else a shared root domain when an ambiguous
    /// multi-service brand maps cleanly to one company site (e.g. "Apple" → "apple.com",
    /// "GitHub" → "github.com", "Adobe" → "adobe.com").
    public func domain(for merchantName: String, product: String? = nil, existingDomain: String? = nil) -> String? {
        reconcile(name: merchantName, product: product, existingDomain: existingDomain).domain
    }

    /// Matches a product string such as "iCloud+ with 200 GB (Monthly)" against catalog names.
    private func serviceMatchingProduct(_ raw: String) -> Service? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let exact = service(named: trimmed) { return exact }
        let foldedProduct = Self.folded(trimmed).text
        var best: Service?
        var tied = false
        for entry in foldedNames {
            let name = entry.folded
            guard name.count >= 4, foldedProduct.hasPrefix(name) else { continue }
            if foldedProduct.count > name.count {
                let next = foldedProduct[foldedProduct.index(foldedProduct.startIndex, offsetBy: name.count)]
                guard next == " " || next == "(" || next == "-" || next == "–" || next == "/" else { continue }
            }
            if let current = best {
                if entry.service.name.count > current.name.count {
                    best = entry.service
                    tied = false
                } else if entry.service.name.count == current.name.count {
                    tied = true
                }
            } else {
                best = entry.service
            }
        }
        return tied ? nil : best
    }

    /// Billing-company and sibling-product names that appear on bank statements instead of the catalog name.
    private static let billingAliases: [String: String] = [
        "openai": "chatgpt",
        "codex": "chatgpt",
        "anthropic": "claude",
        "xai": "grok",
        "grokbot": "grok",
        "spacexsi": "grok",
        "spacexai": "grok",
        "anysphere": "cursor",
        "agilebits": "1password",
    ]

    /// Plan, tier, and country suffixes stripped when deriving a catalog service's brand stem.
    private static let brandStripSuffixes: [String] = [
        "personal plan", "switch online", "game pass", "creative cloud", "acrobat pro",
        "coding plan", "developer program", "music unlimited", "music premium", "by vercel",
        "m plan", "ai pro", "premium", "pro", "plus", "turbo", "nitro", "go", "online",
        "vpn", "select", "vibe", "italia", "spain", "france", "uk", "us", "clubs uk",
    ]

    private func servicesMatchingBrand(_ raw: String) -> [Service] {
        var words = Self.brandWords(raw)
        let cleaned = words.joined()
        guard cleaned.count >= 3 else { return [] }
        let query = Self.billingAliases[cleaned] ?? cleaned
        if let exact = byBrandKey[query], !exact.isEmpty {
            return exact
        }
        // Fallback: strip trailing corporate/subsidiary/regional qualifiers such as
        // "Basic Fit Ii Sa" → "basicfit", "Netflix International B.V." → "netflix".
        while words.count > 1, let last = words.last, Self.subsidiarySuffixes.contains(last) {
            words.removeLast()
            let stem = words.joined()
            guard stem.count >= 4 else { break }
            let aliased = Self.billingAliases[stem] ?? stem
            if let matches = byBrandKey[aliased], !matches.isEmpty {
                return matches
            }
        }
        return []
    }

    private static func serviceBrandKeys(_ service: Service) -> Set<String> {
        var keys = Set<String>()
        var text = folded(service.name).text
        // Remove parentheticals like "(SuperGrok)" or "(Wenxin)".
        if let paren = text.firstIndex(of: "(") {
            text = String(text[..<paren]).trimmingCharacters(in: .whitespaces)
        }
        let fullKey = compactKey(text)
        if !fullKey.isEmpty { keys.insert(fullKey) }

        // Strip leading "the " or "super ".
        var stem = text
        for lead in ["the ", "super "] where stem.hasPrefix(lead) {
            stem = String(stem.dropFirst(lead.count))
        }
        // Strip one or two trailing plan/tier/country descriptors ("Spotify Premium" → "spotify",
        // "Iliad Italia" → "iliad", "Apple TV" → keep "apple tv" AND first brand word if multi-word
        // brand shares a root like "Apple ...").
        var changed = true
        while changed {
            changed = false
            for suffix in brandStripSuffixes where stem.hasSuffix(" " + suffix) {
                let candidate = String(stem.dropLast(suffix.count + 1)).trimmingCharacters(in: .whitespaces)
                if candidate.count >= 2 {
                    stem = candidate
                    changed = true
                    break
                }
            }
        }
        let stemKey = compactKey(stem)
        if stemKey.count >= 3 { keys.insert(stemKey) }

        // First distinctive word for multi-word brand families ("Apple TV", "Google One", "GitHub Pro")
        // so ambiguous multi-service families collide properly and share a root domain.
        let words = stem.split(whereSeparator: \.isWhitespace).map(String.init)
        if words.count >= 2 {
            let first = compactKey(words[0])
            let rootLabel = domainLabel(of: registrableRoot(of: service.website))
            if first.count >= 3 && first == rootLabel {
                keys.insert(first)
            }
        }

        // Domain label ("spotify.com" → "spotify", "duolingo.com" → "duolingo").
        let label = domainLabel(of: registrableRoot(of: service.website))
        if label.count >= 3 { keys.insert(label) }
        return keys
    }

    private static let legalSuffixes: Set<String> = [
        "inc", "llc", "ltd", "limited", "corp", "corporation", "co", "gmbh", "ag",
        "sa", "sas", "sarl", "spa", "srl", "srls", "bv", "nv", "ab", "as", "oy", "plc", "sl",
    ]

    /// Corporate entity numerals, regional/subsidiary qualifiers, and subscription plan-tier words
    /// commonly appended on bank statements or billing portals (e.g. "Basic Fit II S.A.",
    /// "Netflix International B.V.", "ChatGPT Pro 100", "ChatGPT Plus", "Claude Pro").
    private static let subsidiarySuffixes: Set<String> = [
        "ii", "iii", "iv", "international", "intl", "europe", "eu",
        "france", "fr", "italia", "italy", "it", "deutschland", "germany", "de",
        "espana", "spain", "es", "nederland", "nl", "belgium", "be", "uk", "us", "usa",
        "group", "holding", "holdings", "services", "payments", "billing", "distribution",
        "pro", "plus", "max", "ultra", "premium", "starter", "basic", "standard",
        "team", "teams", "business", "enterprise", "individual", "family", "student",
        "plan", "monthly", "annual", "yearly",
    ]

    static func brandKey(_ raw: String) -> String {
        brandWords(raw).joined()
    }

    private static func brandWords(_ raw: String) -> [String] {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        // Collapse dotted legal abbreviations ("B.V." / "B.V" → "bv", "S.p.A." → "spa", "S.r.l." → "srl", "S.A." → "sa").
        text = text.replacingOccurrences(of: #"(?<=\b[a-z])\.(?=[a-z]\b)"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?<=\b[a-z]{2})\.(?=[a-z]\b)"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?<=\b[a-z]{3})\.(?=[a-z]\b)"#, with: "", options: .regularExpression)
        for lead in ["the ", "super "] where text.hasPrefix(lead) {
            text = String(text.dropFirst(lead.count))
        }
        var words: [String] = []
        var current = ""
        for ch in text {
            if ch.isLetter || ch.isNumber {
                current.append(ch)
            } else if !current.isEmpty {
                words.append(current)
                current = ""
            }
        }
        if !current.isEmpty { words.append(current) }
        while words.count > 1, let last = words.last, legalSuffixes.contains(last) {
            words.removeLast()
        }
        return words
    }

    private static func compactKey(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .filter { $0.isLetter || $0.isNumber }
    }

    private static func registrableRoot(of host: String) -> String {
        let labels = host.lowercased().split(separator: ".").map(String.init)
        guard labels.count >= 2 else { return host.lowercased() }
        let twoPartSuffixes: Set<String> = ["co.uk", "org.uk", "com.au", "com.br", "co.jp", "co.nz"]
        let lastTwo = labels.suffix(2).joined(separator: ".")
        if twoPartSuffixes.contains(lastTwo), labels.count >= 3 {
            return labels.suffix(3).joined(separator: ".")
        }
        return lastTwo
    }

    private static func domainLabel(of root: String) -> String {
        compactKey(String(root.split(separator: ".").first ?? Substring(root)))
    }

    /// Every website in the list, once each, in list order: what the logo prefetch fetches.
    public var domains: [String] {
        var seen = Set<String>()
        return services.map(\.website).filter { seen.insert($0).inserted }
    }

    // MARK: Categories

    /// The user's category for a category name of the list. The list uses the seeded names,
    /// so the seeded category's fixed ID is found first and used while the user still has
    /// it (renamed or not). Otherwise a category of theirs with the same name, ignoring case,
    /// accents and "&" against "and"; otherwise Other. Never makes a category.
    public static func categoryID(for listCategory: String, in categories: [OboloCore.Category]) -> OboloCore.Category.ID {
        let key = categoryKey(listCategory)
        if let seeded = OboloCore.Category.seeded.first(where: { categoryKey($0.name) == key }),
           categories.contains(where: { $0.id == seeded.id }) {
            return seeded.id
        }
        if let own = categories.first(where: { categoryKey($0.name) == key }) { return own.id }
        return OboloCore.Category.fallbackID
    }

    /// A category name as `categoryID` compares it: folded, "&" read as "and", spaces collapsed.
    public static func categoryKey(_ name: String) -> String {
        folded(name).text
            .replacingOccurrences(of: "&", with: " and ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    // MARK: Import

    /// An Import prefill with what the list knows about its service, where the scan found
    /// nothing: the website, the category and the account page. What the scan found wins.
    public static func filling(_ prefill: SubscriptionFormPrefill, from service: Service?,
                               categories: [OboloCore.Category]) -> SubscriptionFormPrefill {
        guard let service else { return prefill }
        var filled = prefill
        let website = prefill.website?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if website.isEmpty { filled.website = service.website }
        if prefill.categoryID == nil { filled.categoryID = categoryID(for: service.category, in: categories) }
        if prefill.manageURLText == nil, let manage = service.manageURL { filled.manageURLText = manage }
        return filled
    }

    // MARK: Folding

    /// Text with case and accents removed, one folded piece per original character, so a
    /// match in the folded text maps back to the original spelling.
    struct Folded: Equatable, Sendable {
        let text: String
        /// For each character of `text`, the offset of the original character it came from.
        let origins: [Int]
    }

    static func folded(_ text: String) -> Folded {
        var folded = ""
        var origins: [Int] = []
        for (offset, character) in text.enumerated() {
            let piece = String(character).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            folded += piece
            origins += Array(repeating: offset, count: piece.count)
        }
        return Folded(text: folded, origins: origins)
    }

    /// Where `query` starts in `name`: at its start, or right after a space.
    private static func matchOffset(of query: String, in name: String) -> Int? {
        if name.hasPrefix(query) { return 0 }
        let characters = Array(name)
        for index in characters.indices.dropFirst() where characters[index - 1] == " " {
            if String(characters[index...]).hasPrefix(query) { return index }
        }
        return nil
    }

    private static func split(_ service: Service, folded: Folded, at offset: Int, length: Int) -> Suggestion {
        let original = Array(service.name)
        let start = folded.origins[offset]
        let end = min(original.count, folded.origins[min(offset + length, folded.origins.count) - 1] + 1)
        return Suggestion(service: service, before: String(original[..<start]),
                          match: String(original[start..<end]), after: String(original[end...]))
    }
}
