#if DEBUG
import CloudKit
import Foundation
import ImageIO
import OboloCore

/// Libraries for looking at Home's edge cases: `-fixture twelve`. Debug builds only. A
/// fixture is written to a temporary file and opened from there, so the library on the
/// device is neither read nor changed.
enum LibraryFixture: String, CaseIterable {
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
    /// One of each thing a card or a sheet can say: currencies with and without a rate, an
    /// estimate, no date, a trial, cancelled with and without access left, long names.
    case mixed
    /// `mixed`, with the longest lines a Detail sheet can have.
    case detail
    /// For Calendar: a day with twelve payments, days with one, two and three, every cycle, a
    /// payment without a rate, a price that changed, a cancelled plan's past payments.
    case calendar
    /// A hundred subscriptions.
    case hundred
    /// The boards' sample, with made-up names: fourteen subscriptions in six categories, AI
    /// tools the biggest and Chat Assistant its biggest item. Home's UI tests drive it.
    case board

    /// Exercise opt-in and retry against a signed-out account without creating a CloudKit engine.
    @MainActor static func offlineSync(store: DocumentStore) -> LibrarySync {
        let folder = store.url.deletingLastPathComponent()
        return LibrarySync(
            environment: CloudEnvironment(entitlements: [
                "com.apple.developer.icloud-container-environment": "Development",
                "com.apple.developer.icloud-container-identifiers": [CloudKitSyncService.containerIdentifier],
                "com.apple.developer.icloud-services": ["CloudKit"],
            ]),
            deviceStore: DeviceStateStore(url: folder.appending(path: UUID().uuidString)),
            makeService: {
                CloudKitSyncService(
                    stateStore: CloudSyncStateStore(url: folder.appending(path: "offline.json")),
                    libraryStore: store, iconsDirectory: folder, logos: LogoStore.shared,
                    startsEngine: false, accountStatus: { .noAccount }
                )
            }
        )
    }

    /// What logo lookups answer in a fixture, so that nothing is ever asked over the
    /// network: `-logoStub found` draws one, anything else finds none.
    struct LogoStub: LogoFetching {
        let isFound = UserDefaults.standard.string(forKey: "logoStub") == "found"

        func fetchWithDarkVariant(domain: String, allowGoogleFallback: Bool) async -> (logo: Data?, dark: Data?) {
            try? await Task.sleep(for: .milliseconds(400))
            guard isFound else { return (nil, nil) }
            let context = CGContext(
                data: nil, width: 128, height: 128, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
            context?.setFillColor(red: 0.1, green: 0.6, blue: 0.3, alpha: 1)
            context?.fillEllipse(in: CGRect(x: 16, y: 16, width: 96, height: 96))
            let data = NSMutableData()
            guard let image = context?.makeImage(),
                  let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)
            else { return (nil, nil) }
            CGImageDestinationAddImage(destination, image, nil)
            return CGImageDestinationFinalize(destination) ? (data as Data, nil) : (nil, nil)
        }

        func fetchDarkVersion(domain: String) async -> Data? { nil }
    }

    /// What rate lookups answer in a fixture: `-rateStub 0.95` gives every currency that rate,
    /// anything else has no connection.
    struct RatesStub: RateFetching {
        let rate = Decimal(string: UserDefaults.standard.string(forKey: "rateStub") ?? "")

        func fetch(base: String, symbols: [String]) async throws -> (asOf: Date, ratesToBase: [String: Decimal]) {
            try? await Task.sleep(for: .milliseconds(400))
            guard let rate else { throw RateService.Failure.offline }
            return (AppClock.now(), Dictionary(uniqueKeysWithValues: symbols.map { ($0, rate) }))
        }
    }

    /// The store to open for `-fixture`, if one was asked for.
    static func requestedStore() -> DocumentStore? {
        guard let fixture = UserDefaults.standard.string(forKey: "fixture").flatMap(LibraryFixture.init) else { return nil }
        let folder = FileManager.default.temporaryDirectory.appending(path: "fixture-\(fixture.rawValue)", directoryHint: .isDirectory)
        let url = folder.appending(path: DocumentStore.fileName, directoryHint: .notDirectory)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var document = fixture.document
            // `-theme light`.
            if let theme = UserDefaults.standard.string(forKey: "theme").flatMap(AppearanceSetting.init) { document.settings.appearance = theme }
            try DocumentStore.encode(document).write(to: url, options: .atomic)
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
        case .empty, .mixed, .detail, .calendar, .board: []
        case .hundred: Self.thinCategories.enumerated().map { index, entry in
            (entry.name, entry.tint, (0..<(index == 0 ? 10 : 9)).map { "\(3 + index + $0).99" })
        }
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
        if self == .mixed || self == .detail { return Self.mixedDocument(withLongLines: self == .detail) }
        if self == .calendar { return Self.calendarDocument }
        if self == .board { return Self.boardDocument }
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

    private static func mixedDocument(withLongLines: Bool = false) -> StoreDocument {
        let calendar = Calendar.autoupdatingCurrent
        let today = calendar.startOfDay(for: AppClock.now())
        func day(_ days: Int) -> BillingDay {
            BillingDay(calendar.date(byAdding: .day, value: days, to: today) ?? today, calendar: calendar)
        }
        func one(
            _ name: String, _ category: String, _ price: String, _ currency: String = "EUR",
            cycle: BillingCycle = .monthly, anchor: BillingDay? = nil, change: (Subscription) -> Subscription = { $0 }
        ) -> Subscription {
            change(Subscription(
                name: name,
                categoryID: OboloCore.Category.seeded.first(named: category)?.id ?? OboloCore.Category.fallbackID,
                price: Decimal(string: price, locale: Locale(identifier: "en_US_POSIX")) ?? 1,
                currency: currency, cycle: cycle, anchorDate: anchor,
                createdAt: Date(timeIntervalSince1970: 1_767_225_600)
            ))
        }
        func with(_ change: @escaping (inout Subscription) -> Void) -> (Subscription) -> Subscription {
            { var next = $0; change(&next); return next }
        }
        let subscriptions = [
            one("Weekly box", "Other", "12.50", cycle: .weekly, anchor: day(-400)),
            one("Dollar plan", "AI tools", "121.71", "USD", anchor: day(-364)),
            one("No rate at all", "AI tools", "9.99", "CHF", anchor: day(-100)),
            one("Large yearly", "Software", "12345.67", cycle: .yearly, anchor: day(-800)),
            one("A subscription with a name far too long for its card", "Streaming", "12345.67", "USD", anchor: day(-60)),
            one("Estimate", "Utilities & telecom", "80.00", anchor: day(-200), change: with { $0.isEstimate = true }),
            one("No date", "Music", "10.99"),
            one("Not yet", "Music", "4.99", anchor: day(20)),
            one("Trial", "Software", "19.99", anchor: day(5), change: with { $0.status = .trial; $0.endsOn = day(5) }),
            one("Domain", "Software", "24.00", cycle: .everyTwoYears, anchor: day(-1500)),
            one("Quarterly", "News & media", "30.00", cycle: .quarterly, anchor: day(-900)),
            one("Old monthly", "Fitness & health", "14.99", anchor: day(-2100), change: with {
                $0.manageURL = URL(string: "https://example.com/account")
                $0.reminderLeadDays = 2
            }),
            one("Access left", "Streaming", "7.99", anchor: day(-300), change: with {
                $0.status = .cancelled; $0.billingStoppedOn = day(-10); $0.endsOn = day(25)
            }),
            one("Access over", "Streaming", "5.99", anchor: day(-500), change: with {
                $0.status = .cancelled; $0.billingStoppedOn = day(-100); $0.endsOn = day(-60)
            }),
            one("Cancelled", "Gaming", "99.00", cycle: .yearly, anchor: day(-1000), change: with {
                $0.status = .cancelled; $0.billingStoppedOn = day(-30)
            }),
        ]
        let long = withLongLines ? [
            one("Long quarterly", "News & media", "1109.80", cycle: .quarterly, anchor: day(-900), change: with { $0.isEstimate = true }),
            one("Long trial", "Utilities & telecom", "29.99", anchor: day(25), change: with { $0.status = .trial; $0.endsOn = day(25) }),
            one("Long cancelled", "Utilities & telecom", "29.99", "USD", anchor: day(-300), change: with {
                $0.status = .cancelled; $0.billingStoppedOn = day(-10); $0.endsOn = day(25)
            }),
            one("Long total", "Insurance", "12345.67", "USD", cycle: .everyTwoYears, anchor: day(-2600)),
            one("Mixed history", "Software", "20.00", "USD", anchor: day(-2700), change: with {
                $0.priceChanges = [
                    PriceChange(effectiveFrom: day(-2700), price: 1200, currency: "CAD"),
                    PriceChange(effectiveFrom: day(-2300), price: 1200, currency: "CHF"),
                    PriceChange(effectiveFrom: day(-1900), price: 1200, currency: "EUR"),
                ]
                $0.currentPriceSince = day(-1500)
            }),
        ] : []
        return StoreDocument(
            subscriptions: subscriptions + long, categories: OboloCore.Category.seeded,
            rates: RateTable(base: "EUR", rates: ["USD": Rate(value: 0.861, updatedAt: today)]), settings: Settings(baseCurrency: "EUR")
        )
    }

    private static var boardDocument: StoreDocument {
        let calendar = Calendar.autoupdatingCurrent
        func day(_ year: Int, _ month: Int, _ day: Int) -> BillingDay {
            BillingDay(calendar.date(from: DateComponents(year: year, month: month, day: day)) ?? .now, calendar: calendar)
        }
        // The boards' order and hues.
        let hues: [(String, CategoryHue)] = [
            ("Streaming", .rose), ("Music", .magenta), ("Software", .rose), ("Cloud storage", .olive), ("AI tools", .blue),
            ("Security & VPN", .violet), ("News & media", .olive), ("Gaming", .lime), ("Fitness & health", .green),
            ("Utilities & telecom", .sky), ("Insurance", .slate), ("Other", .gray),
        ]
        let categories = hues.enumerated().map { index, entry in
            let seeded = OboloCore.Category.seeded.first(named: entry.0)
            return OboloCore.Category(id: seeded?.id ?? UUID(), name: entry.0, tint: entry.1, sortOrder: index)
        }
        func one(
            _ name: String, _ category: String, _ price: String, cycle: BillingCycle = .monthly, on anchor: BillingDay?,
            change: (inout Subscription) -> Void = { _ in }
        ) -> Subscription {
            var subscription = Subscription(
                name: name,
                categoryID: categories.first(named: category)?.id ?? OboloCore.Category.fallbackID,
                price: Decimal(string: price, locale: Locale(identifier: "en_US_POSIX")) ?? 1,
                currency: "EUR", cycle: cycle, anchorDate: anchor, createdAt: Date(timeIntervalSince1970: 1_767_225_600)
            )
            change(&subscription)
            return subscription
        }
        let subscriptions = [
            one("Chat Assistant", "AI tools", "104.80", on: day(2026, 1, 1)),
            one("Code Assistant", "AI tools", "21.96", on: day(2026, 1, 20)),
            one("Gym Plus", "Fitness & health", "14.99", on: day(2026, 1, 1)),
            one("Workout Log", "Fitness & health", "33.96", cycle: .yearly, on: nil),
            one("Food Diary", "Fitness & health", "8.88", cycle: .yearly, on: day(2026, 5, 2)),
            one("Travel eSIM", "Utilities & telecom", "7.99", on: day(2026, 1, 4)),
            one("Mobile Plan", "Utilities & telecom", "7.99", on: day(2026, 1, 15)) {
                $0.priceChanges = [PriceChange(effectiveFrom: day(2026, 1, 15), price: Decimal(string: "11.19", locale: Locale(identifier: "en_US_POSIX")) ?? 1, currency: "EUR")]
                $0.currentPriceSince = day(2026, 11, 15)
            },
            one("Developer Program", "Software", "99.00", cycle: .yearly, on: day(2025, 8, 14)),
            one("Web Hosting", "Software", "12.24", cycle: .yearly, on: day(2026, 2, 11)),
            one("Domain Name", "Software", "10.20", cycle: .yearly, on: day(2026, 6, 7)),
            one("Password Manager", "Security & VPN", "46.80", cycle: .yearly, on: day(2026, 4, 18)),
            one("VPN Service", "Security & VPN", "39.96", cycle: .yearly, on: day(2026, 9, 22)),
            one("Photo Storage", "Cloud storage", "2.99", on: day(2026, 1, 25)),
            one("Drive Storage", "Cloud storage", "19.99", cycle: .yearly, on: day(2026, 7, 3)),
        ]
        return StoreDocument(
            subscriptions: subscriptions, categories: categories,
            rates: RateTable(base: "EUR"), settings: Settings(baseCurrency: "EUR")
        )
    }

    private static var calendarDocument: StoreDocument {
        let calendar = Calendar.autoupdatingCurrent
        let today = calendar.startOfDay(for: AppClock.now())
        /// A day of a month, so many months from this one.
        func day(_ number: Int, months: Int = -6) -> BillingDay {
            let month = MonthRange.start(of: today, offsetByMonths: months, calendar: calendar)
            return BillingDay(calendar.date(byAdding: .day, value: number - 1, to: month) ?? month, calendar: calendar)
        }
        func one(
            _ name: String, _ category: String, _ price: String, _ currency: String = "EUR",
            cycle: BillingCycle = .monthly, on anchor: BillingDay, change: (inout Subscription) -> Void = { _ in }
        ) -> Subscription {
            var subscription = Subscription(
                name: name,
                categoryID: OboloCore.Category.seeded.first(named: category)?.id ?? OboloCore.Category.fallbackID,
                price: Decimal(string: price, locale: Locale(identifier: "en_US_POSIX")) ?? 1,
                currency: currency, cycle: cycle, anchorDate: anchor, createdAt: Date(timeIntervalSince1970: 1_767_225_600)
            )
            change(&subscription)
            return subscription
        }
        let twelve = (1...12).map { one("Day plan \($0 < 10 ? "0" : "")\($0)", "Other", "\($0).99", on: day(15)) }
        let others = [
            one("Single", "Music", "10.99", on: day(3)),
            one("Yearly domain", "Software", "24.00", cycle: .yearly, on: day(10, months: -12)),
            one("Dollar plan", "AI tools", "121.71", "USD", on: day(19)),
            one("Yearly app", "Software", "59.99", cycle: .yearly, on: day(19, months: -12)) { $0.icon = .emoji("📱") },
            one("Three A", "Streaming", "7.99", on: day(25)),
            one("Three B", "Streaming", "8.99", on: day(25)) { $0.isEstimate = true },
            one("Three C", "Insurance", "90.00", cycle: .quarterly, on: day(25)),
            one("Francs", "Gaming", "9.99", "CHF", on: day(12)),
            one("Francs too", "Gaming", "4.99", "CHF", on: day(13)),
            one("Euros beside them", "Gaming", "5.99", on: day(13)),
            one("Weekly box", "Other", "12.50", cycle: .weekly, on: day(6)),
            one("Raised", "Cloud storage", "20.00", on: day(21)) {
                $0.priceChanges = [PriceChange(effectiveFrom: day(21), price: 10, currency: "EUR")]
                $0.currentPriceSince = day(1, months: -1)
            },
            one("Stopped", "Fitness & health", "14.99", on: day(22)) {
                $0.status = .cancelled
                $0.billingStoppedOn = day(27, months: 0)
            },
        ]
        return StoreDocument(
            subscriptions: twelve + others, categories: OboloCore.Category.seeded,
            rates: RateTable(base: "EUR", rates: ["USD": Rate(value: 0.861, updatedAt: today)]), settings: Settings(baseCurrency: "EUR")
        )
    }
}
#endif
