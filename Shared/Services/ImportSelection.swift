import Foundation
import Observation
import OboloCore

/// Index the static row details once, then maintain the footer and category option as boxes change.
@MainActor @Observable
final class ImportPreviewSelection {
    struct RowDetails {
        let isImportable: Bool
        let knownSubscription: Subscription?
        let monthly: Decimal?
        let newCategoryKey: String?
    }

    let detailsByLine: [Int: RowDetails]
    let checkCount: Int
    let errorCount: Int

    private let selectableLines: [Int]
    private let newCategoryNames: [String]
    private let existingCategoryHues: [String: CategoryHue]
    private let newCategoryHues: [String: CategoryHue]
    private let fallbackHue: CategoryHue

    private(set) var selected: Set<Int>
    private(set) var selectedMonthly: Decimal = 0
    private(set) var selectedNewCategories: [String] = []

    var hasSelectableRows: Bool { !selectableLines.isEmpty }
    var allSelected: Bool { hasSelectableRows && selected.count == selectableLines.count }

    init(preview: ImportPreview, document: StoreDocument, selected: Set<Int>? = nil) {
        newCategoryNames = preview.newCategoryNames
        let existingByID = Dictionary(document.subscriptions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let existingByName = Dictionary(document.subscriptions.map { ($0.name.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        let newCategories = Set(preview.newCategoryNames.map { $0.lowercased() })

        var detailsByLine: [Int: RowDetails] = [:]
        var selectableLines: [Int] = []
        var selectedLines: Set<Int> = []
        var checkCount = 0
        var errorCount = 0
        for row in preview.rows {
            let line = row.lineNumber
            let severity = row.severity
            if severity == .error { errorCount += 1 }
            guard let subscription = row.subscription else { continue }
            let known = existingByID[subscription.id] ?? existingByName[subscription.name.lowercased()]
            let monthly = Normalizer.monthlyInBase(
                price: subscription.price,
                currency: subscription.currency,
                cycle: subscription.cycle,
                rates: document.rates
            )
            let categoryKey = row.categoryName.lowercased()
            detailsByLine[line] = RowDetails(
                isImportable: severity != .error,
                knownSubscription: known,
                monthly: monthly,
                newCategoryKey: newCategories.contains(categoryKey) ? categoryKey : nil
            )
            guard severity != .error else { continue }
            selectableLines.append(line)
            if known != nil || subscription.anchorDate == nil || severity == .warning { checkCount += 1 }
            if selected?.contains(line) ?? (known == nil) { selectedLines.insert(line) }
        }
        self.detailsByLine = detailsByLine
        self.checkCount = checkCount
        self.errorCount = errorCount
        self.selectableLines = selectableLines
        self.selected = selectedLines
        existingCategoryHues = Dictionary(document.categories.map {
            ($0.name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil), $0.tint)
        }, uniquingKeysWith: { first, _ in first })
        newCategoryHues = Dictionary(preview.newCategoryNames.enumerated().map { index, name in
            (name.folding(options: .caseInsensitive, locale: nil), CategoryHue.roundRobin(document.categories.count + index))
        }, uniquingKeysWith: { first, _ in first })
        fallbackHue = CategoryHue.roundRobin(document.categories.count)
        rebuildSummary()
    }

    func selectAll(_ on: Bool) {
        selected = on ? Set(selectableLines) : []
        rebuildSummary()
    }

    func setSelected(_ line: Int, to on: Bool) {
        guard detailsByLine[line]?.isImportable == true, selected.contains(line) != on else { return }
        if on { selected.insert(line) } else { selected.remove(line) }
        rebuildSummary()
    }

    func isNewCategory(_ name: String) -> Bool {
        newCategoryHues[name.folding(options: .caseInsensitive, locale: nil)] != nil
    }

    func categoryHue(for name: String) -> CategoryHue {
        let displayName = name.isEmpty ? OboloCore.Category.fallbackName : name
        let existingKey = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        return existingCategoryHues[existingKey]
            ?? newCategoryHues[name.folding(options: .caseInsensitive, locale: nil)]
            ?? fallbackHue
    }

    private func rebuildSummary() {
        var total: Decimal = 0
        var usedCategories: Set<String> = []
        for line in selectableLines where selected.contains(line) {
            guard let details = detailsByLine[line] else { continue }
            total += details.monthly ?? 0
            if let category = details.newCategoryKey { usedCategories.insert(category) }
        }
        selectedMonthly = total
        selectedNewCategories = newCategoryNames.filter { usedCategories.contains($0.lowercased()) }
    }
}

/// The one thing to say about a row, most pressing first: an error (never imported),
/// then "Already in Obolo", "No first payment", then the first warning, each short.
struct ImportRowFlag: Equatable {
    let text: String
    let isError: Bool

    init?(_ row: ImportRow, isDuplicate: Bool) {
        if let error = row.issues.first(where: { $0.severity == .error }) ?? (row.subscription == nil ? .error("") : nil) {
            self.init(text: Self.errorText(error), isError: true)
        } else if isDuplicate {
            self.init(text: "Already in Obolo", isError: false)
        } else if row.subscription?.anchorDate == nil {
            self.init(text: "No first payment", isError: false)
        } else if let warning = row.issues.first(where: { $0.severity == .warning }) {
            self.init(text: Self.warningText(warning), isError: false)
        } else {
            return nil
        }
    }

    private init(text: String, isError: Bool) {
        self.text = text
        self.isError = isError
    }

    /// "Mobile is new", "Mobile and Home are new".
    static func newCategories(_ names: [String]) -> String {
        "\(ListFormatter.localizedString(byJoining: names)) \(names.count == 1 ? "is" : "are") new"
    }

    private static func errorText(_ issue: ImportIssue) -> String {
        switch field(issue) {
        case .name: "No name"
        case .price: "Unreadable price"
        case .cycle: "Unreadable cycle"
        default: "Skipped"
        }
    }

    private static func warningText(_ issue: ImportIssue) -> String {
        switch field(issue) {
        case .price: "Missing price"
        case .currency: "Currency guessed"
        case .anchorDate, .currentPriceSince, .billingStoppedOn, .endsOn: "Date unreadable"
        case .priceHistory: "Part of history"
        case .status, .active: "Status guessed"
        case .manageURL, .website: "Link unreadable"
        default: "Check row"
        }
    }

    /// Which field an issue is about, from the header it names.
    private static func field(_ issue: ImportIssue) -> CSVField? {
        guard let column = issue.column else { return nil }
        return CSVField.matching(header: column)
    }
}
