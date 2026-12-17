import Foundation
import OboloCore
import Testing
@testable import OboloImport

/// Obolo's list of services: the suggestions under the Name field, which category a service
/// is filed under, what a pick fills in, and what Import learns from the list. A small
/// synthetic list of well-known brands, and the real `Services.json` read from disk.
@Suite struct ServiceCatalogTests {
    typealias Service = ServiceCatalog.Service

    static let catalog = ServiceCatalog(services: [
        Service(name: "Google Drive", category: "Cloud storage", website: "one.google.com",
                manageURL: "https://one.google.com/storage"),
        Service(name: "Dropbox", category: "Cloud storage", website: "dropbox.com",
                manageURL: "https://www.dropbox.com/account/plan"),
        Service(name: "Dribbble Pro", category: "Software", website: "dribbble.com"),
        Service(name: "DreamHost", category: "Utilities & telecom", website: "www.dreamhost.com"),
        Service(name: "Netflix", category: "Streaming", website: "netflix.com",
                manageURL: "https://www.netflix.com/account"),
        Service(name: "Crème Club", category: "Other", website: "creme.example"),
        Service(name: "Spotify", category: "Music", website: "spotify.com"),
        Service(name: "GitHub Copilot", category: "AI tools", website: "github.com"),
        Service(name: "GitHub Pro", category: "Software", website: "github.com"),
    ])

    static func names(_ typed: String, in catalog: ServiceCatalog = catalog) -> [String] {
        catalog.suggestions(for: typed).map(\.service.name)
    }

    // MARK: The real list

    static var servicesFile: URL {
        URL(fileURLWithPath: #filePath)          // …/ImportTests/ServiceCatalogTests.swift
            .deletingLastPathComponent()          // …/ImportTests
            .deletingLastPathComponent()          // Mac
            .deletingLastPathComponent()          // Apps
            .deletingLastPathComponent()          // repository root
            .appendingPathComponent("Packages/Import/Sources/OboloImport/Catalog/Services.json")
    }

    @Test func theBundledListDecodesAndEveryCategoryIsSeeded() throws {
        let catalog = ServiceCatalog(data: try Data(contentsOf: Self.servicesFile))
        #expect(catalog.services.count == 288)
        for service in catalog.services {
            let id = ServiceCatalog.categoryID(for: service.category, in: Category.seeded)
            let seeded = try #require(Category.seeded.first { $0.id == id })
            #expect(ServiceCatalog.categoryKey(seeded.name) == ServiceCatalog.categoryKey(service.category),
                    "\(service.name): \(service.category)")
            // Every website is stored as a row's would be: no scheme, no www.
            #expect(Subscription.normalizedDomain(service.website) == service.website, "\(service.website)")
            #expect(!service.name.isEmpty)
        }
        #expect(catalog.domains.count == Set(catalog.services.map(\.website)).count)
    }

    @Test func aMissingOrBrokenFileGivesAnEmptyList() {
        #expect(ServiceCatalog(data: nil).services.isEmpty)
        #expect(ServiceCatalog(data: Data("{not json".utf8)).services.isEmpty)
        #expect(ServiceCatalog(data: Data(#"[{"name": "Netflix"}]"#.utf8)).services.isEmpty)
        #expect(ServiceCatalog(data: nil).suggestions(for: "Netflix").isEmpty)
    }

    @Test func websitesAreNormalised() {
        #expect(Self.catalog.service(named: "DreamHost")?.website == "dreamhost.com")
    }

    // MARK: Suggestions

    @Test func nameStartsComeBeforeWordStartsEachInListOrder() {
        #expect(Self.names("Dr") == ["Dropbox", "Dribbble Pro", "DreamHost", "Google Drive"])
        #expect(Self.names("dr") == Self.names("DR"))
        #expect(Self.names("google dr") == ["Google Drive"])
        #expect(Self.names("pro") == ["Dribbble Pro", "GitHub Pro"])
    }

    @Test func fromTwoCharactersAfterTrimming() {
        #expect(Self.names("D").isEmpty)
        #expect(Self.names(" d ").isEmpty)
        #expect(Self.names("  dr  ") == Self.names("Dr"))
        #expect(Self.names("").isEmpty)
    }

    @Test func accentsAndCaseDoNotCountAndTheSplitKeepsTheServiceSpelling() throws {
        let row = try #require(Self.catalog.suggestions(for: "CREME").first)
        #expect(row.service.name == "Crème Club")
        #expect(row.before == "")
        #expect(row.match == "Crème")
        #expect(row.after == " Club")
        let word = try #require(Self.catalog.suggestions(for: "google dr").first)
        #expect([word.before, word.match, word.after] == ["", "Google Dr", "ive"])
        let inside = try #require(Self.catalog.suggestions(for: "dri").last)
        #expect([inside.before, inside.match, inside.after] == ["Google ", "Dri", "ve"])
    }

    @Test func onlyAtTheStartOfAWord() {
        #expect(Self.names("ropbox").isEmpty)
        #expect(Self.names("box").isEmpty)
        #expect(Self.names("zz").isEmpty)
    }

    @Test func atMostFive() {
        let many = ServiceCatalog(services: (1...8).map { Service(name: "Stream \($0)", category: "Streaming",
                                                                   website: "stream\($0).example") })
        #expect(Self.names("st", in: many) == ["Stream 1", "Stream 2", "Stream 3", "Stream 4", "Stream 5"])
    }

    @Test func noneWhenTheNameIsAServiceExactly() {
        #expect(Self.names("Netflix").isEmpty)
        #expect(Self.names("netflix ").isEmpty)
        #expect(Self.names("creme club").isEmpty)
        #expect(Self.names("Netfli") == ["Netflix"])
    }

    @Test func serviceNamedIsExactWithTheSameFolding() {
        #expect(Self.catalog.service(named: "SPOTIFY")?.name == "Spotify")
        #expect(Self.catalog.service(named: "Creme club")?.name == "Crème Club")
        #expect(Self.catalog.service(named: "Spotif") == nil)
        #expect(Self.catalog.service(named: "  ") == nil)
    }

    @Test func importFindsByNameThenByAnUnsharedWebsite() {
        #expect(Self.catalog.service(forDomain: "dropbox.com", name: "Dropbox Inc")?.name == "Dropbox")
        #expect(Self.catalog.service(forDomain: "https://www.dropbox.com/", name: "Receipts")?.name == "Dropbox")
        // Two services on github.com: the website alone says nothing.
        #expect(Self.catalog.service(forDomain: "github.com", name: "GitHub") == nil)
        #expect(Self.catalog.service(forDomain: "github.com", name: "GitHub Pro")?.name == "GitHub Pro")
        // The name wins over the website.
        #expect(Self.catalog.service(forDomain: "dropbox.com", name: "Netflix")?.name == "Netflix")
        #expect(Self.catalog.service(forDomain: nil, name: "Unknown shop") == nil)
        #expect(Self.catalog.service(forDomain: "shop.example", name: "Unknown shop") == nil)
    }

    @Test func brandStemAndProductReconciliationMatchesUniqueServicesWithoutGuessingAmbiguousFamilies() {
        let rich = ServiceCatalog(services: [
            Service(name: "Spotify Premium", category: "Music", website: "spotify.com", manageURL: "https://www.spotify.com/account/"),
            Service(name: "Iliad Italia", category: "Utilities & telecom", website: "iliad.it", manageURL: "https://www.iliad.it/account/"),
            Service(name: "Super Duolingo", category: "Other", website: "duolingo.com"),
            Service(name: "ChatGPT", category: "AI tools", website: "chatgpt.com"),
            Service(name: "Claude", category: "AI tools", website: "claude.ai"),
            Service(name: "iCloud+", category: "Cloud storage", website: "icloud.com"),
            Service(name: "Apple TV", category: "Streaming", website: "tv.apple.com"),
            Service(name: "Apple Music", category: "Music", website: "music.apple.com"),
            Service(name: "Apple One", category: "Other", website: "apple.com"),
            Service(name: "GitHub Pro", category: "Software", website: "github.com"),
            Service(name: "GitHub Copilot", category: "AI tools", website: "github.com"),
            Service(name: "Vodafone Italia", category: "Utilities & telecom", website: "vodafone.it"),
            Service(name: "Vodafone UK", category: "Utilities & telecom", website: "vodafone.co.uk"),
        ])

        // Plan/country-suffixed and parent-company billing names match uniquely.
        #expect(rich.service(forDomain: nil, name: "Spotify")?.name == "Spotify Premium")
        #expect(rich.service(forDomain: nil, name: "Iliad")?.name == "Iliad Italia")
        #expect(rich.service(forDomain: nil, name: "Duolingo")?.name == "Super Duolingo")
        #expect(rich.service(forDomain: nil, name: "OpenAI")?.name == "ChatGPT")
        #expect(rich.service(forDomain: nil, name: "Anthropic")?.name == "Claude")
        // Product name disambiguates multi-service brands (e.g. Apple + iCloud+ with 200 GB).
        #expect(rich.service(forDomain: "apple.com", name: "Apple", product: "iCloud+ with 200 GB (Monthly)")?.name == "iCloud+")

        // Ambiguous families never guess a single service/category...
        #expect(rich.service(forDomain: nil, name: "Apple") == nil)
        #expect(rich.service(forDomain: nil, name: "GitHub") == nil)
        #expect(rich.service(forDomain: nil, name: "Vodafone") == nil)
        // ...but still resolve their shared root domain for logos when unambiguous.
        #expect(rich.domain(for: "Apple") == "apple.com")
        #expect(rich.domain(for: "GitHub") == "github.com")
        #expect(rich.domain(for: "Vodafone") == nil)
    }

    @Test func domainsOnceEachInListOrder() {
        #expect(Self.catalog.domains == ["one.google.com", "dropbox.com", "dribbble.com", "dreamhost.com", "netflix.com",
                                         "creme.example", "spotify.com", "github.com"])
    }

    // MARK: Categories

    static let streaming = Category.seeded[0]
    static let security = Category.seeded[5]

    @Test func aSeededCategoryIsFoundByItsFixedIDEvenRenamed() {
        var renamed = Category.seeded
        renamed[0].name = "Film e serie"
        #expect(ServiceCatalog.categoryID(for: "Streaming", in: renamed) == Self.streaming.id)
        #expect(ServiceCatalog.categoryID(for: "Streaming", in: Category.seeded) == Self.streaming.id)
        #expect(ServiceCatalog.categoryID(for: "Other", in: Category.seeded) == Category.fallbackID)
    }

    @Test func otherwiseTheUsersOwnCategoryOfTheSameName() {
        let own = Category(name: "security and vpn", tint: .blue, sortOrder: 3)
        let streams = Category(name: "Stréaming", tint: .rose, sortOrder: 4)
        let categories = Category.seeded.filter { $0.id != Self.security.id && $0.id != Self.streaming.id } + [own, streams]
        #expect(ServiceCatalog.categoryID(for: "Security & VPN", in: categories) == own.id)
        #expect(ServiceCatalog.categoryID(for: "Streaming", in: categories) == streams.id)
    }

    @Test func otherwiseOtherAndNothingIsCreated() {
        let categories = Category.seeded.filter { $0.id != Self.security.id }
        #expect(ServiceCatalog.categoryID(for: "Security & VPN", in: categories) == Category.fallbackID)
        #expect(ServiceCatalog.categoryID(for: "Pet food", in: Category.seeded) == Category.fallbackID)
    }

    // MARK: Import

    @Test func whatTheScanFoundWins() throws {
        let netflix = try #require(Self.catalog.service(named: "Netflix"))
        let scanned = SubscriptionFormPrefill(name: "Netflix", website: "netflix.co.uk",
                                              categoryID: Self.security.id, manageURLText: "https://example.com/plan")
        #expect(ServiceCatalog.filling(scanned, from: netflix, categories: Category.seeded) == scanned)
    }

    @Test func theListFillsWhatTheScanDidNotFind() throws {
        let netflix = try #require(Self.catalog.service(named: "Netflix"))
        let filled = ServiceCatalog.filling(SubscriptionFormPrefill(name: "Netflix", price: 13),
                                            from: netflix, categories: Category.seeded)
        #expect(filled.website == "netflix.com")
        #expect(filled.categoryID == Self.streaming.id)
        #expect(filled.manageURLText == "https://www.netflix.com/account")
        #expect(filled.name == "Netflix")
        #expect(filled.price == 13)
        let blankWebsite = ServiceCatalog.filling(SubscriptionFormPrefill(name: "Netflix", website: " "),
                                                  from: netflix, categories: Category.seeded)
        #expect(blankWebsite.website == "netflix.com")
        let none = SubscriptionFormPrefill(name: "Corner shop")
        #expect(ServiceCatalog.filling(none, from: nil, categories: Category.seeded) == none)
        let dribbble = try #require(Self.catalog.service(named: "Dribbble Pro"))
        #expect(ServiceCatalog.filling(none, from: dribbble, categories: Category.seeded).manageURLText == nil)
    }
}

/// The suggestion panel's behaviour: typing, keys, hover and clicks.
@Suite struct ServiceSuggestTests {
    static let catalog = ServiceCatalogTests.catalog

    static func typed(_ text: String) -> ServiceSuggest {
        var suggest = ServiceSuggest()
        suggest.typed(text, in: catalog)
        return suggest
    }

    @Test func typingOpensOnTheFirstRow() {
        let suggest = Self.typed("Dr")
        #expect(suggest.isOpen)
        #expect(suggest.rows.count == 4)
        #expect(suggest.highlighted == 0)
        #expect(!Self.typed("D").isOpen)
        #expect(!Self.typed("zz").isOpen)
        #expect(!Self.typed("Netflix").isOpen)
    }

    @Test func arrowsMoveAndStopAtTheEnds() {
        var suggest = Self.typed("Dr")
        #expect(suggest.press(.up, typed: "Dr") == .handled)
        #expect(suggest.highlighted == 0)
        for _ in 0..<6 { _ = suggest.press(.down, typed: "Dr") }
        #expect(suggest.highlighted == 3)
        _ = suggest.press(.up, typed: "Dr")
        #expect(suggest.highlighted == 2)
    }

    @Test func typingAgainStartsOnTheFirstRow() {
        var suggest = Self.typed("Dr")
        _ = suggest.press(.down, typed: "Dr")
        suggest.typed("Dre", in: Self.catalog)
        #expect(suggest.highlighted == 0)
        #expect(suggest.rows.map(\.service.name) == ["DreamHost"])
    }

    @Test func returnPicksTheHighlightedRowAndCloses() {
        var suggest = Self.typed("Dr")
        _ = suggest.press(.down, typed: "Dr")
        #expect(suggest.press(.return, typed: "Dr") == .pick(Self.catalog.services[2]))
        #expect(!suggest.isOpen)
    }

    @Test func escapeKeepsTheTextAndStaysClosedUntilItChanges() {
        var suggest = Self.typed("Dr")
        #expect(suggest.press(.escape, typed: "Dr") == .handled)
        #expect(!suggest.isOpen)
        // A second Esc is the sheet's again.
        #expect(suggest.press(.escape, typed: "Dr") == .passOn)
        suggest.typed("Dr", in: Self.catalog)
        #expect(!suggest.isOpen)
        suggest.typed("Dro", in: Self.catalog)
        #expect(suggest.isOpen)
        #expect(suggest.rows.map(\.service.name) == ["Dropbox"])
    }

    @Test func tabClosesAndMovesFocusAsUsual() {
        var suggest = Self.typed("Dr")
        #expect(suggest.press(.tab, typed: "Dr") == .passOn)
        #expect(!suggest.isOpen)
    }

    @Test func keysWhileClosedAreNotThePanels() {
        var suggest = ServiceSuggest()
        for key in [ServiceSuggest.Key.up, .down, .return, .escape, .tab] {
            #expect(suggest.press(key, typed: "") == .passOn)
        }
    }

    @Test func hoverHighlightsAndAClickPicks() {
        var suggest = Self.typed("Dr")
        suggest.hover(2)
        #expect(suggest.highlighted == 2)
        suggest.hover(9)
        #expect(suggest.highlighted == 2)
        #expect(suggest.click(3)?.name == "Google Drive")
        #expect(!suggest.isOpen)
        #expect(suggest.click(0) == nil)
    }

    @Test func closingKeepsNothingOpen() {
        var suggest = Self.typed("Dr")
        suggest.close()
        #expect(!suggest.isOpen)
        // Focus back in the field and typing: it opens again.
        suggest.typed("Dro", in: Self.catalog)
        #expect(suggest.isOpen)
    }

    @Test func keyCodes() {
        #expect(ServiceSuggest.Key(keyCode: 126, withModifier: false) == .up)
        #expect(ServiceSuggest.Key(keyCode: 125, withModifier: false) == .down)
        #expect(ServiceSuggest.Key(keyCode: 36, withModifier: false) == .return)
        #expect(ServiceSuggest.Key(keyCode: 76, withModifier: false) == .return)
        #expect(ServiceSuggest.Key(keyCode: 53, withModifier: false) == .escape)
        #expect(ServiceSuggest.Key(keyCode: 48, withModifier: false) == .tab)
        #expect(ServiceSuggest.Key(keyCode: 0, withModifier: false) == nil)
        // ⌘↩ is the sheet's Add.
        #expect(ServiceSuggest.Key(keyCode: 36, withModifier: true) == nil)
    }

    @Test func words() throws {
        #expect(ServiceSuggest.listName == "Services")
        #expect(ServiceSuggest.hints == ["↑↓ choose", "↩ fill in", "esc keep what you typed"])
        let row = try #require(Self.typed("Net").rows.first)
        #expect(ServiceSuggest.accessibilityLabel(row, category: "Streaming") == "Netflix, Streaming")
        #expect(ServiceSuggest.accessibilityLabel(row, category: "") == "Netflix")
        #expect(ServiceSuggest.initial(row.service) == "N")
    }
}

/// What a pick fills in the New sheet, and what it leaves to the user.
@Suite struct ServiceFillTests {
    static let catalog = ServiceCatalogTests.catalog
    static let streaming = Category.seeded[0].id
    static let cloud = Category.seeded[3].id
    static let music = Category.seeded[1].id

    static func service(_ name: String) -> ServiceCatalog.Service {
        catalog.service(named: name)!
    }

    static func newDraft(_ prefill: SubscriptionFormPrefill? = nil) -> SubscriptionDraft {
        let template = Subscription(name: "", categoryID: Category.fallbackID, price: 0, currency: "EUR", cycle: .monthly)
        return SubscriptionDraft(template, isNew: true, prefill: prefill)
    }

    @Test func aPickFillsTheNameAndTheEmptyFields() {
        let draft = Self.newDraft()
        let fill = ServiceFill(newSheet: draft, prefill: nil)
        let result = fill.applying(Self.service("Netflix"), categoryID: Self.streaming, to: draft, setsName: true)
        #expect(result.draft.name == "Netflix")
        #expect(result.draft.websiteText == "netflix.com")
        #expect(result.draft.categoryID == Self.streaming)
        #expect(result.draft.manageURLText == "https://www.netflix.com/account")
    }

    @Test func whatTheUserTypedOrChoseStays() {
        var draft = Self.newDraft()
        var fill = ServiceFill(newSheet: draft, prefill: nil)
        draft.websiteText = "my-netflix.example"
        draft.manageURLText = "https://example.com/mine"
        fill.choose(.category)
        let result = fill.applying(Self.service("Netflix"), categoryID: Self.streaming, to: draft, setsName: true)
        #expect(result.draft.websiteText == "my-netflix.example")
        #expect(result.draft.manageURLText == "https://example.com/mine")
        #expect(result.draft.categoryID == Category.fallbackID)
    }

    @Test func aCategoryPickedFromThePopoverStaysEvenIfUnchanged() {
        let draft = Self.newDraft()
        var fill = ServiceFill(newSheet: draft, prefill: nil)
        fill.choose(.category)
        let result = fill.applying(Self.service("Spotify"), categoryID: Self.music, to: draft, setsName: true)
        #expect(result.draft.categoryID == Category.fallbackID)
        #expect(result.draft.websiteText == "spotify.com")
    }

    @Test func aLaterPickReplacesWhatTheListFilled() {
        let draft = Self.newDraft()
        let first = ServiceFill(newSheet: draft, prefill: nil)
            .applying(Self.service("Netflix"), categoryID: Self.streaming, to: draft, setsName: true)
        let second = first.fill.applying(Self.service("Dropbox"), categoryID: Self.cloud, to: first.draft, setsName: true)
        #expect(second.draft.name == "Dropbox")
        #expect(second.draft.websiteText == "dropbox.com")
        #expect(second.draft.categoryID == Self.cloud)
        #expect(second.draft.manageURLText == "https://www.dropbox.com/account/plan")
    }

    @Test func aFilledFieldTheUserEditedIsTheirs() {
        let draft = Self.newDraft()
        var first = ServiceFill(newSheet: draft, prefill: nil)
            .applying(Self.service("Netflix"), categoryID: Self.streaming, to: draft, setsName: true)
        first.draft.websiteText = "netflix.co.uk"
        let second = first.fill.applying(Self.service("Dropbox"), categoryID: Self.cloud, to: first.draft, setsName: true)
        #expect(second.draft.websiteText == "netflix.co.uk")
        #expect(second.draft.categoryID == Self.cloud)
    }

    @Test func aServiceWithNoAccountPageClearsOnlyAnAutofilledLink() {
        let draft = Self.newDraft()
        let first = ServiceFill(newSheet: draft, prefill: nil)
            .applying(Self.service("Netflix"), categoryID: Self.streaming, to: draft, setsName: true)
        let second = first.fill.applying(Self.service("Dribbble Pro"), categoryID: Category.seeded[2].id,
                                         to: first.draft, setsName: true)
        #expect(second.draft.manageURLText.isEmpty)
        #expect(second.draft.websiteText == "dribbble.com")

        let third = second.fill.applying(Self.service("Dropbox"), categoryID: Self.cloud, to: second.draft, setsName: true)
        #expect(third.draft.manageURLText == "https://www.dropbox.com/account/plan")

        var edited = first.draft
        edited.manageURLText = "https://example.com/my-plan"
        let custom = first.fill.applying(Self.service("Dribbble Pro"), categoryID: Category.fallbackID, to: edited, setsName: true)
        #expect(custom.draft.manageURLText == edited.manageURLText)
    }

    @Test func aNameTypedOutKeepsItsSpelling() {
        var draft = Self.newDraft()
        draft.name = "netflix"
        let result = ServiceFill(newSheet: draft, prefill: nil)
            .applying(Self.service("Netflix"), categoryID: Self.streaming, to: draft, setsName: false)
        #expect(result.draft.name == "netflix")
        #expect(result.draft.websiteText == "netflix.com")
    }

    @Test func whatAnImportSheetOpenedWithIsNeverReplaced() {
        let prefill = SubscriptionFormPrefill(name: "Netflix", website: "netflix.co.uk", categoryID: Self.music,
                                              manageURLText: "https://example.com/scan")
        let draft = Self.newDraft(prefill)
        let result = ServiceFill(newSheet: draft, prefill: prefill)
            .applying(Self.service("Dropbox"), categoryID: Self.cloud, to: draft, setsName: true)
        #expect(result.draft.name == "Dropbox")
        #expect(result.draft.websiteText == "netflix.co.uk")
        #expect(result.draft.categoryID == Self.music)
        #expect(result.draft.manageURLText == "https://example.com/scan")
    }

    @Test func anImportSheetWithoutAWebsiteTakesTheLists() {
        let prefill = SubscriptionFormPrefill(name: "Spotify", price: 11)
        let draft = Self.newDraft(prefill)
        let result = ServiceFill(newSheet: draft, prefill: prefill)
            .applying(Self.service("Spotify"), categoryID: Self.music, to: draft, setsName: false)
        #expect(result.draft.websiteText == "spotify.com")
        #expect(result.draft.categoryID == Self.music)
    }

    @Test func nothingIsFillableOutsideANewSheet() {
        let draft = Self.newDraft()
        let result = ServiceFill(opened: ServiceFill.Values(draft), fillable: [])
            .applying(Self.service("Netflix"), categoryID: Self.streaming, to: draft, setsName: false)
        #expect(result.draft == draft)
    }
}
