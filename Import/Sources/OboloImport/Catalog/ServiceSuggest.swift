import Foundation
import OboloCore

/// The suggestion panel under the New subscription sheet's Name field, as a value: what was
/// typed goes in, the rows, the highlighted one and whether the panel shows come out; a key
/// goes in, what it does comes out. The sheet only draws it and passes keys and clicks on.
///
/// The panel never takes the keyboard: the Name field keeps it, and the sheet hands this
/// the few keys the panel answers while it shows.
public struct ServiceSuggest: Equatable, Sendable {
    /// The keys the panel answers.
    public enum Key: Equatable, Sendable {
        case up, down, `return`, escape, tab

        /// The key of a key-down event, from its key code and whether Command, Option or
        /// Control was held; nil for every other key, which goes to the field as usual.
        public init?(keyCode: UInt16, withModifier: Bool) {
            guard !withModifier else { return nil }
            switch keyCode {
            case 126: self = .up
            case 125: self = .down
            case 36, 76: self = .return
            case 53: self = .escape
            case 48: self = .tab
            default: return nil
            }
        }
    }

    public enum Outcome: Equatable, Sendable {
        /// Not the panel's: the key goes on to the field and the sheet as usual.
        case passOn
        /// The panel used the key; nothing else sees it.
        case handled
        /// Fill the form from this service.
        case pick(ServiceCatalog.Service)
    }

    public private(set) var rows: [ServiceCatalog.Suggestion] = []
    public private(set) var highlighted = 0
    /// Esc closed the panel over this text: it stays closed until the text changes.
    private var keptText: String?

    public init() {}

    public var isOpen: Bool { !rows.isEmpty }

    /// The Name field changed while it had focus. Opens the panel on the first row, or
    /// closes it when nothing matches or the name is a service's exactly.
    public mutating func typed(_ text: String, in catalog: ServiceCatalog) {
        if let keptText, keptText == text { return }
        keptText = nil
        rows = catalog.suggestions(for: text)
        highlighted = 0
    }

    /// The pointer is over a row.
    public mutating func hover(_ index: Int) {
        guard rows.indices.contains(index) else { return }
        highlighted = index
    }

    /// A click on a row: the service to fill in from.
    public mutating func click(_ index: Int) -> ServiceCatalog.Service? {
        guard rows.indices.contains(index) else { return nil }
        let service = rows[index].service
        close()
        return service
    }

    /// Focus left the Name field, or a click landed elsewhere: closed, the text as typed.
    public mutating func close() {
        rows = []
        highlighted = 0
    }

    /// A key while the Name field has focus. `text`: the name as typed, which Esc keeps.
    public mutating func press(_ key: Key, typed text: String) -> Outcome {
        guard isOpen else { return .passOn }
        switch key {
        case .up:
            highlighted = max(0, highlighted - 1)
            return .handled
        case .down:
            highlighted = min(rows.count - 1, highlighted + 1)
            return .handled
        case .return:
            let service = rows[highlighted].service
            close()
            return .pick(service)
        case .escape:
            // Keeps exactly what was typed, and is the panel's alone: the sheet stays open.
            // The same text does not open it again.
            close()
            keptText = text
            return .handled
        case .tab:
            close()
            return .passOn
        }
    }

    // MARK: Words

    public static let listName = "Services"
    public static let hints = ["↑↓ choose", "↩ fill in", "esc keep what you typed"]

    /// What VoiceOver reads for a row, as the row shows it: the name and the category the pick
    /// would fill.
    public static func accessibilityLabel(_ row: ServiceCatalog.Suggestion, category: String) -> String {
        category.isEmpty ? row.service.name : "\(row.service.name), \(category)"
    }

    /// The tile's letter when no logo is cached.
    public static func initial(_ service: ServiceCatalog.Service) -> String {
        service.name.first.map { String($0).uppercased() } ?? "?"
    }
}

/// What a pick from the list fills in the New subscription sheet besides the name: the
/// website, the category and the account page, each only while it is not the user's. A
/// field is the user's once they typed in it or chose it in this sheet; one the list filled
/// and nobody touched since can be filled again by a later pick. A value the sheet opened
/// with (what an Import scan found) is never replaced.
public struct ServiceFill: Equatable, Sendable {
    public enum Field: Hashable, Sendable { case website, category, manageURL }

    /// The three values, as the sheet holds them.
    public struct Values: Equatable, Sendable {
        public var website: String
        public var categoryID: OboloCore.Category.ID
        public var manageURL: String

        public init(website: String, categoryID: OboloCore.Category.ID, manageURL: String) {
            self.website = website
            self.categoryID = categoryID
            self.manageURL = manageURL
        }

        public init(_ draft: SubscriptionDraft) {
            self.init(website: draft.websiteText, categoryID: draft.categoryID, manageURL: draft.manageURLText)
        }

        public func text(_ field: Field) -> String {
            switch field {
            case .website: website
            case .category: categoryID.uuidString
            case .manageURL: manageURL
            }
        }
    }

    /// The values when the sheet opened.
    public let opened: Values
    /// The fields that opened empty: the only ones the list may fill while they are unchanged.
    public let fillable: Set<Field>
    /// What the list last put in each field it filled.
    public private(set) var filled: [Field: String] = [:]
    /// Fields the user chose in this sheet even when the value did not change (a category
    /// picked from the popover).
    public private(set) var chosen: Set<Field> = []

    public init(opened: Values, fillable: Set<Field>) {
        self.opened = opened
        self.fillable = fillable
    }

    /// For a New sheet: website and account page when they open empty, the category when no
    /// prefill chose one (a plain New starts on the template's).
    public init(newSheet draft: SubscriptionDraft, prefill: SubscriptionFormPrefill?) {
        var fillable = Set<Field>()
        if draft.websiteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { fillable.insert(.website) }
        if draft.manageURLText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { fillable.insert(.manageURL) }
        if prefill?.categoryID == nil { fillable.insert(.category) }
        self.init(opened: Values(draft), fillable: fillable)
    }

    /// The user chose this field's value themselves.
    public mutating func choose(_ field: Field) {
        chosen.insert(field)
    }

    /// Whether the list may write `field` now: not chosen, and still what the list last put
    /// there, or, before it put anything, still as empty as when the sheet opened.
    public func isOpen(_ field: Field, in current: Values) -> Bool {
        guard !chosen.contains(field) else { return false }
        if let filled = filled[field] { return current.text(field) == filled }
        return fillable.contains(field) && current.text(field) == opened.text(field)
    }

    /// The draft filled from `service`, and the record of what was filled. `setsName`: a
    /// pick from the list also writes the service's name; a name typed out exactly keeps
    /// the user's spelling.
    public func applying(_ service: ServiceCatalog.Service, categoryID: OboloCore.Category.ID, to draft: SubscriptionDraft,
                         setsName: Bool) -> (draft: SubscriptionDraft, fill: ServiceFill) {
        var draft = draft
        var fill = self
        let current = Values(draft)
        if setsName { draft.name = service.name }
        if isOpen(.website, in: current) {
            draft.websiteText = service.website
            fill.filled[.website] = service.website
        }
        if isOpen(.category, in: current) {
            draft.categoryID = categoryID
            fill.filled[.category] = categoryID.uuidString
        }
        if isOpen(.manageURL, in: current) {
            // A replacement service may have no account page. Only clear a link
            // the list supplied, never a prefill or a value the user edited.
            draft.manageURLText = service.manageURL ?? opened.manageURL
            fill.filled[.manageURL] = service.manageURL
        }
        return (draft, fill)
    }
}
