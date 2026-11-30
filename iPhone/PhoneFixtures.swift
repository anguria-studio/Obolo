#if DEBUG
import Foundation
import OboloCore

/// Libraries for looking at Home's edge cases: `-fixture twelve`. Debug builds only. A
/// fixture is written to a temporary file and opened from there, so the library on the
/// device is neither read nor changed.
enum PhoneFixture: String, CaseIterable {
    /// Six categories, one with eight subscriptions.
    case many
    /// Twelve categories, from one that takes a quarter down to a few euros.
    case twelve
    /// Eleven thin categories under one that takes nearly everything.
    case thin
    /// One category with two subscriptions, and one subscription alone.
    case category, single
    /// Nothing at all.
    case empty
    /// Large amounts, and a category name too long for its line.
    case large
    /// One category with everything, in the thousands: "12.345,67 €" beside "100%".
    case full

    /// The store to open for `-fixture`, if one was asked for.
    static func requestedStore() -> DocumentStore? {
        guard let fixture = UserDefaults.standard.string(forKey: "fixture").flatMap(PhoneFixture.init) else { return nil }
        let folder = FileManager.default.temporaryDirectory.appending(path: "fixture-\(fixture.rawValue)", directoryHint: .isDirectory)
        let url = folder.appending(path: DocumentStore.fileName, directoryHint: .notDirectory)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try DocumentStore.encode(fixture.document).write(to: url, options: .atomic)
        } catch {
            assertionFailure("Couldn’t write the fixture: \(error)")
        }
        return DocumentStore(url: url)
    }

    /// Each category's name, colour and monthly prices.
    var categories: [(name: String, tint: CategoryHue, prices: [String])] {
        switch self {
        case .many:
            [
                ("AI tools", .blue, ["104.80", "21.96"]),
                ("Streaming", .rose, ["24.99", "17.99", "13.99", "7.99", "7.49", "6.99", "5.99", "4.98"]),
                ("Fitness & health", .green, ["14.99", "2.83", "0.74"]),
                ("Utilities & telecom", .sky, ["7.99", "7.99"]),
                ("Security & VPN", .violet, ["3.90", "3.33"]),
                ("Cloud storage", .olive, ["2.99", "1.67"]),
            ]
        case .twelve:
            [
                ("AI tools", .blue, ["60.00", "21.96"]), ("Insurance", .slate, ["49.90"]),
                ("Streaming", .rose, ["17.99", "13.99", "7.99"]), ("Fitness & health", .green, ["14.99", "9.99"]),
                ("Gaming", .lime, ["12.99", "7.99"]), ("Utilities & telecom", .mint, ["9.99", "9.99"]),
                ("News & media", .olive, ["8.99", "8.00"]), ("Software", .teal, ["8.25", "5.00"]),
                ("Music", .magenta, ["10.99"]), ("Security & VPN", .violet, ["3.90", "3.33"]),
                ("Cloud storage", .sky, ["2.99", "1.67"]), ("Other", .gray, ["3.99"]),
            ]
        case .thin:
            [("Rent & office", .blue, ["900.00", "120.00"])] + Self.thinCategories.enumerated().map { index, entry in
                (entry.name, entry.tint, ["\(4 - Double(index) / 10)", "1.20"])
            }
        case .category: [("Streaming", .rose, ["13.99", "7.99"])]
        case .single: [("Music", .magenta, ["10.99"])]
        case .full: [("Cloud hosting", .blue, ["12000.00", "345.67"])]
        case .empty: []
        case .large:
            [
                ("Cloud hosting, storage and delivery", .blue, ["11000.00", "1345.67"]),
                ("Utilities & telecom", .sky, ["249.90", "120.10"]),
                ("Other", .gray, ["4.00"]),
            ]
        }
    }

    private static let thinCategories: [(name: String, tint: CategoryHue)] = [
        ("Streaming", .rose), ("Music", .magenta), ("Software", .teal), ("Cloud storage", .sky),
        ("AI tools", .violet), ("News & media", .olive), ("Gaming", .lime), ("Fitness & health", .green),
        ("Utilities & telecom", .mint), ("Insurance", .slate), ("Other", .gray),
    ]

    private var document: StoreDocument {
        let categories = self.categories
        var kept: [OboloCore.Category] = []
        var subscriptions: [Subscription] = []
        for (index, entry) in categories.enumerated() {
            let category = OboloCore.Category.seeded.first(named: entry.name).map { seeded in
                OboloCore.Category(id: seeded.id, name: seeded.name, tint: entry.tint, sortOrder: index)
            } ?? OboloCore.Category(name: entry.name, tint: entry.tint, sortOrder: index)
            kept.append(category)
            for (number, price) in entry.prices.enumerated() {
                subscriptions.append(Subscription(
                    name: entry.prices.count == 1 ? entry.name : "\(entry.name) \(number + 1)",
                    categoryID: category.id,
                    price: Decimal(string: price, locale: Locale(identifier: "en_US_POSIX")) ?? 1,
                    currency: "EUR",
                    cycle: .monthly,
                    anchorDate: BillingDay(
                        Calendar.autoupdatingCurrent.date(from: DateComponents(year: 2026, month: 1, day: 1 + (index + number) % 28)) ?? .now,
                        calendar: .autoupdatingCurrent
                    ),
                    createdAt: Date(timeIntervalSince1970: 1_767_225_600)
                ))
            }
        }
        let others = OboloCore.Category.seeded.filter { seeded in !kept.contains { $0.id == seeded.id } }
        return StoreDocument(
            subscriptions: subscriptions, categories: kept + others,
            rates: RateTable(base: "EUR"), settings: Settings(baseCurrency: "EUR")
        )
    }
}
#endif
