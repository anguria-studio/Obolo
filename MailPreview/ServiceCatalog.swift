import Foundation
import OboloCore

/// Obolo's own list of well-known services (`Services.json`, bundled with the app): a name,
/// the seeded category it belongs in, its website and, for most, the page where it is
/// managed or cancelled. Its order is the ranking: earlier services come first in the Name
/// field's suggestions and are fetched first by the logo prefetch.
///
/// Everything here is pure: the New subscription sheet, Import and the logo prefetch ask
/// it, and the tests check it with no view or network involved.
struct ServiceCatalog: Sendable {
    struct Service: Equatable, Hashable, Sendable, Decodable {
        let name: String
        /// One of the seeded category names; `categoryID(for:in:)` finds the user's own.
        let category: String
        /// The domain, normalised as a stored row's (`Subscription.normalizedDomain`).
        let website: String
        let manageURL: String?

        init(name: String, category: String, website: String, manageURL: String? = nil) {
            self.name = name
            self.category = category
            self.website = Subscription.normalizedDomain(website) ?? website
            self.manageURL = manageURL
        }

        private enum CodingKeys: String, CodingKey { case name, category, website, manageURL }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.init(name: try container.decode(String.self, forKey: .name),
                      category: try container.decode(String.self, forKey: .category),
                      website: try container.decode(String.self, forKey: .website),
                      manageURL: try container.decodeIfPresent(String.self, forKey: .manageURL))
        }
    }

    /// One row of the Name field's suggestions: the service, and its name split around the
    /// part that matched what was typed, in the service's own spelling.
    struct Suggestion: Equatable, Sendable {
        let service: Service
        let before: String
        let match: String
        let after: String
    }

    let services: [Service]

    init(services: [Service]) {
        self.services = services
    }

    /// The list decoded from `data`; nothing when it is missing or cannot be read, so a
    /// broken file costs the suggestions and never the app.
    init(data: Data?) {
        services = data.flatMap { try? JSONDecoder().decode([Service].self, from: $0) } ?? []
    }

    /// The list bundled with the app, read once.
    static let bundled: ServiceCatalog = {
        let url = Bundle.main.url(forResource: "Services", withExtension: "json")
        return ServiceCatalog(data: url.flatMap { try? Data(contentsOf: $0) })
    }()

    /// Suggestions start at two characters.
    static let minimumTyped = 2
    static let maximumSuggestions = 5

    // MARK: Suggestions

    /// The services whose name starts with what was typed, then those with a word that
    /// does ("Dr" finds Dropbox and Google Drive), each in list order, at most five. Case
    /// and accents do not count. Nothing below two characters, when nothing matches, or
    /// when the typed name already is a service's name.
    func suggestions(for typed: String) -> [Suggestion] {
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
    func service(named name: String) -> Service? {
        let target = Self.folded(name.trimmingCharacters(in: .whitespacesAndNewlines)).text
        guard !target.isEmpty else { return nil }
        return services.first { Self.folded($0.name).text == target }
    }

    /// The service an Import suggestion is: its exact name first, else the only service
    /// whose website is `domain`. Several services share some domains (two plans on one
    /// site): then none, unless the name says which.
    func service(forDomain domain: String?, name: String) -> Service? {
        if let named = service(named: name) { return named }
        guard let domain = Subscription.normalizedDomain(domain) else { return nil }
        let matches = services.filter { $0.website == domain }
        return matches.count == 1 ? matches[0] : nil
    }

    /// Every website in the list, once each, in list order: what the logo prefetch fetches.
    var domains: [String] {
        var seen = Set<String>()
        return services.map(\.website).filter { seen.insert($0).inserted }
    }

    // MARK: Categories

    /// The user's category for a category name of the list. The list uses the seeded names,
    /// so the seeded category's fixed ID is found first and used while the user still has
    /// it (renamed or not). Otherwise a category of theirs with the same name, ignoring case,
    /// accents and "&" against "and"; otherwise Other. Never makes a category.
    static func categoryID(for listCategory: String, in categories: [OboloCore.Category]) -> OboloCore.Category.ID {
        let key = categoryKey(listCategory)
        if let seeded = OboloCore.Category.seeded.first(where: { categoryKey($0.name) == key }),
           categories.contains(where: { $0.id == seeded.id }) {
            return seeded.id
        }
        if let own = categories.first(where: { categoryKey($0.name) == key }) { return own.id }
        return OboloCore.Category.fallbackID
    }

    /// A category name as `categoryID` compares it: folded, "&" read as "and", spaces collapsed.
    static func categoryKey(_ name: String) -> String {
        folded(name).text
            .replacingOccurrences(of: "&", with: " and ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    // MARK: Import

    /// An Import prefill with what the list knows about its service, where the scan found
    /// nothing: the website, the category and the account page. What the scan found wins.
    static func filling(_ prefill: SubscriptionFormPrefill, from service: Service?,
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
