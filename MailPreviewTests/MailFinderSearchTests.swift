import Foundation
import OboloCore
import Testing
@testable import OboloImport

/// ⌘F on the Import results: matching, filtering across the lists and the field's words,
/// from synthetic rows.
@Suite struct MailFinderSearchTests {
    typealias S = MailFinderSearch
    typealias P = MailFinderPresentation
    typealias T = MailFinderPresentationTests
    typealias R = MailFinderResultsTests

    static func merchant(_ name: String) -> MerchantIdentity {
        MerchantIdentity(name: name, key: name.lowercased(), domain: nil)
    }

    static func candidate(_ name: String, subjects: [String] = ["Your receipt"], file: String? = nil) -> SubscriptionCandidate {
        var evidence = subjects.enumerated().map { index, subject in
            R.mail(T.date(2026, 11, 14 - index), id: "\(name)-\(index)@mail.example", subject: subject, merchant: merchant(name))
        }
        if let file {
            var item = R.mail(T.date(2026, 10, 2), id: "\(name)-file", subject: "", merchant: merchant(name))
            item.file = FileSource(name: file, kind: .pdf, page: 2)
            evidence.append(item)
        }
        return T.candidate(id: name, merchant: merchant(name), evidence: evidence)
    }

    static func dismissed(_ name: String, _ reason: DismissedMerchant.Reason = .oneOff,
                          subject: String = "Order confirmation") -> DismissedMerchant {
        DismissedMerchant(merchant: merchant(name), reason: reason, basis: "Synthetic.",
                          evidence: [R.mail(T.date(2026, 9, 1), id: "\(name)@mail.example", subject: subject, merchant: merchant(name))])
    }

    static func names(_ candidates: [SubscriptionCandidate]) -> [String] { candidates.map(\.merchant.name) }

    // MARK: Matching

    @Test func matchingIgnoresCaseAndAccentsBothWays() {
        #expect(S.contains("Café Crème Club", "cafe"))
        #expect(S.contains("Café Crème Club", "CREME"))
        #expect(S.contains("cafe society", "CAFÉ"))
        #expect(S.contains("Linea Fibra", "fibra"))
        #expect(!S.contains("Linea Fibra", "fiber"))
    }

    @Test func highlightIsARangeInTheOriginalName() throws {
        let name = "Le Café Crème Club"
        let range = try #require(S.highlight(name, query: "cafe"))
        #expect(name[range] == "Café")
        let crème = try #require(S.highlight(name, query: "CREME C"))
        #expect(name[crème] == "Crème C")
        // Decomposed accents fold too, and the range still covers the original characters.
        let decomposed = "Cafe\u{301} Cre\u{300}me"
        let match = try #require(S.highlight(decomposed, query: "creme"))
        #expect(decomposed[match] == "Cre\u{300}me")
    }

    @Test func highlightMarksTheFirstOccurrenceOnly() throws {
        let name = "Northwind North"
        let range = try #require(S.highlight(name, query: "north"))
        #expect(range.lowerBound == name.startIndex)
        #expect(name[range] == "North")
    }

    @Test func noQueryNoHighlight() {
        #expect(S.highlight("Linea Fibra", query: nil) == nil)
        #expect(S.highlight("Linea Fibra", query: "cloud") == nil)
    }

    @Test func aRowFoundByCategoryOnlyIsNotMarked() {
        let fields = S.fields(Self.candidate("Linea Fibra"), category: "Utilities")
        #expect(S.matches(fields, query: "utilit"))
        #expect(S.highlight(fields.name, query: "utilit") == nil)
    }

    @Test func aRowFoundByAnEmailSubjectOrFileNameOnlyIsNotMarked() {
        let mail = S.fields(Self.candidate("Northwind Cloud", subjects: ["Your Northwind invoice", "Storage renewal"]), category: nil)
        #expect(S.matches(mail, query: "renewal"))
        #expect(S.highlight(mail.name, query: "renewal") == nil)

        let file = S.fields(Self.candidate("Linea Fibra", file: "estratto-conto-ottobre.pdf"), category: nil)
        #expect(S.matches(file, query: "ottobre"))
        #expect(S.highlight(file.name, query: "ottobre") == nil)
        // The file's name, not the page the opened row adds to it.
        #expect(!S.matches(file, query: "page 2"))
    }

    @Test func aNotSubscriptionIsSearchedByItsReasonAndItsEmails() {
        let item = Self.dismissed("Café Crème Club", .usage, subject: "Your loyalty points")
        #expect(S.matches(S.fields(item), query: "usage"))
        #expect(S.matches(S.fields(item), query: "LOYALTY"))
        #expect(S.matches(S.fields(item), query: "creme"))
        #expect(!S.matches(S.fields(item), query: "one-off"))
    }

    // MARK: Filtering

    @Test func emptyOrBlankTextFiltersNothing() {
        let rows = [Self.candidate("Linea Fibra"), Self.candidate("Northwind Cloud")]
        #expect(S.query("") == nil)
        #expect(S.query("   \n ") == nil)
        #expect(Self.names(S.filter(rows, query: S.query("  ")) { S.fields($0, category: nil) }) == ["Linea Fibra", "Northwind Cloud"])
    }

    @Test func surroundingSpacesAreIgnored() {
        #expect(S.query("  fibra ") == "fibra")
        let rows = [Self.candidate("Linea Fibra"), Self.candidate("Northwind Cloud")]
        #expect(Self.names(S.filter(rows, query: S.query(" fibra  ")) { S.fields($0, category: nil) }) == ["Linea Fibra"])
    }

    @Test func filteringReachesEveryListIncludingRowsBehindShowMore() {
        // Not subscriptions shows its first six until "Show N more": the eighth must still be found.
        let dismissed = (1...7).map { Self.dismissed("Shop \($0)") } + [Self.dismissed("Northwind Market")]
        #expect(P.shownRows(.notSubscriptions, total: dismissed.count, expanded: false) < dismissed.count)
        let found = [Self.candidate("Linea Fibra"), Self.candidate("Northwind Cloud")]
        let query = S.query("northwind")
        let foundHits = S.filter(found, query: query) { S.fields($0, category: nil) }
        let notHits = S.filter(dismissed, query: query) { S.fields($0) }
        #expect(Self.names(foundHits) == ["Northwind Cloud"])
        #expect(notHits.map(\.merchant.name) == ["Northwind Market"])
    }

    @Test func filteringKeepsTheListsOrder() {
        let rows = [Self.candidate("Northwind Cloud"), Self.candidate("Linea Fibra"), Self.candidate("Northwind Mail")]
        #expect(Self.names(S.filter(rows, query: "northwind") { S.fields($0, category: nil) }) == ["Northwind Cloud", "Northwind Mail"])
    }

    // MARK: Lists

    @Test func everyListWearsItsLabelAndCount() {
        #expect(S.label(.found, count: 3) == "Found · 3")
        #expect(S.label(.alreadyAdded, count: 1) == "Already added · 1")
        #expect(S.label(.notSubscriptions, count: 2) == "Not subscriptions · 2")
    }

    @Test func listsWithNoMatchHide() {
        let all: [P.Card] = [.found, .alreadyAdded, .notSubscriptions]
        #expect(S.cards(all, matches: [.found: 0, .alreadyAdded: 1, .notSubscriptions: 2]) == [.alreadyAdded, .notSubscriptions])
        #expect(S.cards(all, matches: [.found: 3]) == [.found])
        #expect(S.cards(all, matches: [:]).isEmpty)
        // While a scan reads only the found card shows, whatever else would match.
        #expect(S.cards(P.cards(.scanning, alreadyAdded: 4, notSubscriptions: 4),
                        matches: [.found: 1, .alreadyAdded: 1, .notSubscriptions: 1]) == [.found])
    }

    // MARK: Words

    @Test func hitCountSaysResultOrResults() {
        #expect(S.hitCount(1, query: "fibra") == "1 result")
        #expect(S.hitCount(6, query: "fibra") == "6 results")
        #expect(S.hitCount(0, query: "fibra") == "0 results")
        #expect(S.hitCount(0, query: nil) == "")
    }

    @Test func noMatchQuotesTheTrimmedText() {
        #expect(S.noMatch("  xyz ", total: 0) == "Nothing matches “xyz”")
        #expect(S.noMatch("xyz", total: 2) == nil)
        #expect(S.noMatch("   ", total: 0) == nil)
        #expect(S.noMatchHint == "Search looks through names, categories and the emails and files each row came from.")
    }

    @Test func theFieldsWords() {
        #expect(S.placeholder == "Search names, categories and emails")
        #expect(S.lensHelp == "Search (⌘F)")
        #expect(S.lensAccessibility == "Search results")
        #expect(S.closeHelp == "Close (esc)")
        #expect(S.closeAccessibility == "Close search")
    }

    @Test func theLensHidesWhileOpenOrWhileReading() {
        #expect(S.showsLensButton(isOpen: false, state: .finished))
        #expect(S.showsLensButton(isOpen: false, state: .stopped))
        #expect(S.showsLensButton(isOpen: false, state: .incomplete))
        #expect(!S.showsLensButton(isOpen: true, state: .finished))
        #expect(!S.showsLensButton(isOpen: false, state: .scanning))
    }
}
