import XCTest

/// The day the tests hold the app on, so that they read the same whenever they run. Every
/// month they expect is worked out from it. Another day can be given to a run:
/// `TEST_RUNNER_OBOLO_TODAY=2027-01-01 xcodebuild … test`.
///
/// Months are 0 for January, and named as the device names them.
enum TestDay {
    static let text = ProcessInfo.processInfo.environment["OBOLO_TODAY"] ?? "2026-11-29"
    static let year = Int(text.prefix(4))!
    static let month = Int(text.dropFirst(5).prefix(2))! - 1
    /// The year the sample library's record begins, in August.
    static let firstYear = 2025

    private static let calendar = Calendar(identifier: .gregorian)

    private static func date(_ month: Int, _ year: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month + 1, day: 1))!
    }

    /// "August"
    static func name(_ month: Int) -> String { date(month, 2000).formatted(.dateTime.month(.wide)) }
    /// "August 2026"
    static func full(_ month: Int, _ year: Int = year) -> String { date(month, year).formatted(.dateTime.month(.wide).year()) }
    /// "Aug 2026"
    static func short(_ month: Int, _ year: Int = year) -> String {
        date(month, year).formatted(.dateTime.month(.abbreviated).year()).replacingOccurrences(of: ".", with: "")
    }

    @MainActor
    static func launch(_ arguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-today", text] + arguments
        app.launch()
        return app
    }
}

/// Drives Home with real touches: taps that select and last, rail scrubs that clear when
/// the finger lifts, Months scrubs that stay, taps outside that dismiss, and swipes
/// between the charts. Each held gesture can be caught from outside with `xcrun simctl io booted screenshot`.
///
/// Touches use the chart’s 402 × 354 design space (402 × 380 on Months). The library is the `board` fixture
/// (14 subscriptions; AI tools is the biggest category, Chat Assistant its biggest item).
@MainActor
final class HomeScrubUITests: XCTestCase {
    private static let hold: TimeInterval = 2

    override func setUp() {
        continueAfterFailure = false
    }

    private func point(_ app: XCUIApplication, x: CGFloat, chartY: CGFloat) -> XCUICoordinate {
        app.chartPoint(x: x, y: chartY)
    }

    private func readout(_ app: XCUIApplication) -> String {
        app.descendants(matching: .any)["home-readout"].label
    }

    /// Waits for the readout to start with `prefix`.
    private func expectReadout(_ app: XCUIApplication, startsWith prefix: String, file: StaticString = #filePath, line: UInt = #line) {
        let element = app.descendants(matching: .any)["home-readout"]
        let predicate = NSPredicate(format: "label BEGINSWITH %@", prefix)
        let found = XCTNSPredicateExpectation(predicate: predicate, object: element)
        XCTAssertEqual(XCTWaiter().wait(for: [found], timeout: 8), .completed, "Readout: \(element.label)", file: file, line: line)
    }

    /// Waits for the readout to have `text`.
    private func expectReadout(_ app: XCUIApplication, contains text: String, file: StaticString = #filePath, line: UInt = #line) {
        let element = app.descendants(matching: .any)["home-readout"]
        let found = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", text), object: element)
        XCTAssertEqual(XCTWaiter().wait(for: [found], timeout: 8), .completed, "Readout: \(element.label)", file: file, line: line)
    }

    /// Taps the month card: outside every chart.
    private func tapOutside(_ app: XCUIApplication) {
        app.descendants(matching: .any)["home-card"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }

    /// Home opens on Subs; `chart` opens it on another. The library is the boards' sample
    /// unless `fixture` names another, so nothing depends on what the simulator holds.
    private func launch(_ chart: String? = nil, fixture: String = "board") -> XCUIApplication {
        let app = TestDay.launch(["-fixture", fixture])
        XCTAssertTrue(app.descendants(matching: .any)["home-readout"].waitForExistence(timeout: 10))
        expectReadout(app, startsWith: "Per month")
        if chart == "category" {
            let category = app.buttons["Category"].firstMatch
            category.tap()
            XCTAssertTrue(category.waitForSelected())
        }
        return app
    }

    func testSubsComesFirstAndSwipesFollowTheOrder() {
        let app = launch()
        let names = ["Subscriptions", "Category", "Months"]
        XCTAssertTrue(app.buttons["Subscriptions"].firstMatch.isSelected)
        let places = names.map { app.buttons[$0].firstMatch.frame.midX }
        XCTAssertEqual(places, places.sorted())
        XCTAssertEqual(app.descendants(matching: .any)["home-rail"].value as? String, "14 subscriptions, none selected")
        let readout = app.descendants(matching: .any)["home-readout"]
        for name in names.dropFirst() {
            readout.swipeLeft()
            XCTAssertTrue(app.buttons[name].firstMatch.waitForSelected())
        }
        for name in names.dropLast().reversed() {
            readout.swipeRight()
            XCTAssertTrue(app.buttons[name].firstMatch.waitForSelected())
        }
    }

    func testMonthCardAndChartPagingAtLargestTextSize() {
        let app = TestDay.launch([
            "-fixture", "mixed", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
        ])
        let readout = app.descendants(matching: .any)["home-readout"].firstMatch
        // The readout and card are static accessibility groups. Exercise the gestures
        // directly, since XCTest may not find an activation point for either group.
        XCTAssertTrue(readout.waitForExistence(timeout: 10))
        expectReadout(app, startsWith: "Per month")
        let scroll = app.scrollViews["home-scroll"]
        XCTAssertTrue(scroll.exists)

        readout.swipeLeft()
        XCTAssertTrue(app.buttons["Category"].firstMatch.waitForSelected())
        readout.swipeRight()
        XCTAssertTrue(app.buttons["Subscriptions"].firstMatch.waitForSelected())

        let card = app.descendants(matching: .any)["home-card"].firstMatch
        let tabBar = app.tabBars.firstMatch
        XCTAssertTrue(tabBar.exists)
        expectMonth(app, TestDay.month)
        for _ in 0..<3 where card.frame.maxY > tabBar.frame.minY {
            scroll.swipeUp(velocity: .slow)
        }
        XCTAssertFalse(card.frame.isEmpty)
        XCTAssertGreaterThanOrEqual(card.frame.minY, scroll.frame.minY)
        XCTAssertLessThanOrEqual(card.frame.maxY, tabBar.frame.minY)

        let rail = app.descendants(matching: .any)["home-rail"].firstMatch
        XCTAssertTrue(rail.waitForHittable(timeout: 8))
        let restingValue = rail.value as? String ?? ""
        XCTAssertTrue(restingValue.hasSuffix("none selected"))
        func selectSubscription(line: UInt = #line) {
            // In the mixed fixture the large streaming subscription occupies the right side of the ring.
            let target = app.chartPoint(x: 320, y: 186)
            let point = target.screenPoint
            XCTAssertTrue(scroll.frame.contains(point) && point.y < tabBar.frame.minY, "Ring tap at \(point)", line: line)
            target.tap()
            let selected = NSPredicate(format: "value BEGINSWITH %@", "A subscription with a name far too long for its card,")
            XCTAssertTrue(rail.waitUntil(selected, timeout: 8), "Rail after tapping \(point): \(rail.value ?? "")", line: line)
        }
        selectSubscription()
        tapOutside(app)
        XCTAssertTrue(rail.waitForValue(restingValue, timeout: 8))

        selectSubscription()
        app.chartPoint(x: 380, y: 175).press(
            forDuration: 0.1, thenDragTo: app.chartPoint(x: 380, y: 300),
            withVelocity: .slow, thenHoldForDuration: 0.3
        )
        XCTAssertTrue(rail.waitForValue(restingValue, timeout: 8))
    }

    func testCategoryTapsAndScrubs() {
        let app = launch("category")
        let rail = app.descendants(matching: .any)["home-rail"]
        let none = "6 categories, none selected"

        // VoiceOver reads the ruler as one adjustable element.
        XCTAssertEqual(rail.label, "Categories")
        XCTAssertEqual(rail.value as? String, none)

        // A tap on a slab picks the whole category, of the total, and lasts.
        point(app, x: 146, chartY: 254).tap()
        expectReadout(app, startsWith: "AI tools")
        XCTAssertTrue(readout(app).contains("69% of total, 2 subscriptions"), readout(app))
        XCTAssertTrue(rail.waitUntil(NSPredicate(format: "value BEGINSWITH %@", "AI tools")))
        XCTAssertFalse(readout(app).contains("Code Assistant"))

        // A tap on an open piece lights it; a second gives the category back.
        point(app, x: 216, chartY: 295).tap()
        expectReadout(app, contains: "Code Assistant")
        point(app, x: 216, chartY: 295).tap()
        expectReadout(app, contains: "2 subscriptions")
        XCTAssertFalse(readout(app).contains("Code Assistant"))

        // A lit piece goes when the category changes, and does not come back.
        point(app, x: 216, chartY: 295).tap()
        expectReadout(app, contains: "Code Assistant")
        point(app, x: 146, chartY: 168).tap()
        expectReadout(app, startsWith: "Utilities")
        point(app, x: 146, chartY: 254).tap()
        expectReadout(app, startsWith: "AI tools")
        XCTAssertFalse(readout(app).contains("Code Assistant"))

        // A scrub on the ruler, from its left edge, then lifted: back to rest, over the tap
        // and the piece lit before it.
        point(app, x: 216, chartY: 295).tap()
        point(app, x: 352, chartY: 230).press(
            forDuration: 0.1,
            thenDragTo: point(app, x: 352, chartY: 100),
            withVelocity: .slow,
            thenHoldForDuration: Self.hold
        )
        expectReadout(app, startsWith: "Per month")
        XCTAssertEqual(rail.value as? String, none)

        // One past both ends is the same.
        point(app, x: 380, chartY: 200).press(
            forDuration: 0.1, thenDragTo: point(app, x: 380, chartY: 40), withVelocity: .slow, thenHoldForDuration: 0.5
        )
        XCTAssertEqual(rail.value as? String, none)

        // A tap outside dismisses a tapped slab.
        point(app, x: 146, chartY: 254).tap()
        expectReadout(app, startsWith: "AI tools")
        tapOutside(app)
        expectReadout(app, startsWith: "Per month")

        // Empty chart space counts as outside too.
        point(app, x: 146, chartY: 254).tap()
        expectReadout(app, startsWith: "AI tools")
        point(app, x: 40, chartY: 30).tap()
        expectReadout(app, startsWith: "Per month")
    }

    /// The far end of an open slab's pieces can be tapped, up to the ruler's strip.
    func testAnOpenSlabsLastPieceAndACrowdedCategory() {
        let app = launch("category", fixture: "many")
        // Streaming: eight subscriptions, the second slab up.
        point(app, x: 146, chartY: 212).tap()
        expectReadout(app, startsWith: "Streaming")
        XCTAssertTrue(readout(app).contains("8 subscriptions"), readout(app))
        point(app, x: 338, chartY: 190).tap()
        expectReadout(app, contains: "3 others")
        point(app, x: 338, chartY: 190).tap()
        expectReadout(app, contains: "8 subscriptions")
        XCTAssertFalse(readout(app).contains("others"))
    }

    func testEmptyHomeCloudSetup() {
        let app = TestDay.launch(["-fixture", "empty", "-offlineCloud", "YES"])
        let cloud = app.buttons["setup-cloud"]
        let reminders = app.buttons["setup-reminders"]
        let logos = app.buttons["setup-logos"]
        XCTAssertTrue(cloud.waitForExistence(timeout: 10))
        let progress = app.staticTexts.matching(NSPredicate(format: "label ==[c] 'Set up, 0 of 3'")).firstMatch
        XCTAssertLessThan(cloud.frame.midY, reminders.frame.midY)
        XCTAssertLessThan(reminders.frame.midY, logos.frame.midY)
        XCTAssertTrue(progress.exists)
        cloud.tap()
        app.alerts.buttons["Cancel"].tap()
        XCTAssertEqual(cloud.label.lowercased(), "turn on, sync with icloud")
        cloud.tap()
        app.alerts.buttons["Start Sync"].tap()
        XCTAssertTrue(cloud.waitUntil(NSPredicate(format: "label ==[c] 'Retry, Sync with iCloud'"), timeout: 10))
        XCTAssertTrue(progress.exists)
        logos.tap()
        let updated = app.staticTexts.matching(NSPredicate(format: "label ==[c] 'Set up, 1 of 3'")).firstMatch
        XCTAssertTrue(updated.waitForExistence(timeout: 5))
    }

    func testOneSubscriptionAndAnEmptyLibrary() {
        let alone = launch("category", fixture: "single")
        let rail = alone.descendants(matching: .any)["home-rail"]
        XCTAssertEqual(rail.value as? String, "1 category, none selected")
        point(alone, x: 146, chartY: 250).tap()
        expectReadout(alone, startsWith: "Music")
        XCTAssertTrue(readout(alone).contains("100% of total"), readout(alone))

        // An empty library opens on the onboarding, which has no readout to wait for.
        let empty = TestDay.launch(["-homeChart", "category", "-fixture", "empty"])
        XCTAssertTrue(empty.staticTexts["Nothing stacked up yet"].waitForExistence(timeout: 10))
        XCTAssertFalse(empty.descendants(matching: .any)["home-rail"].exists)
    }

    /// The sample's slabs, bottom to top, with the middle of each one's left face at
    /// x 146.
    private static let slabs: [(name: String, y: CGFloat)] = [
        ("AI tools", 254), ("Fitness", 191), ("Utilities", 168), ("Software", 148), ("Security", 130), ("Cloud storage", 115),
    ]

    func testEverySlabPicksItself() {
        let app = launch("category")
        // Nothing open.
        for slab in Self.slabs {
            point(app, x: 146, chartY: slab.y).tap()
            expectReadout(app, startsWith: slab.name)
            tapOutside(app)
            expectReadout(app, startsWith: "Per month")
        }
        // The top face is the top slab's, and the sides reach past the cube's edge.
        point(app, x: 201, chartY: 60).tap()
        expectReadout(app, startsWith: "Cloud storage")
        tapOutside(app)
        point(app, x: 82, chartY: 225).tap()
        expectReadout(app, startsWith: "AI tools")
        tapOutside(app)
        expectReadout(app, startsWith: "Per month")
    }

    func testEveryOtherSlabWithEachOneOpen() {
        let app = launch("category")
        for open in Self.slabs {
            for other in Self.slabs where other.name != open.name {
                point(app, x: 146, chartY: open.y).tap()
                expectReadout(app, startsWith: open.name)
                point(app, x: 146, chartY: other.y).tap()
                expectReadout(app, startsWith: other.name)
                tapOutside(app)
                expectReadout(app, startsWith: "Per month")
            }
        }
    }

    /// A finger that drifts picks where it went down.
    func testADriftingTapPicksWhereItWentDown() {
        let app = launch("category")
        for slab in Self.slabs where ["AI tools", "Software", "Cloud storage"].contains(slab.name) {
            for drift in [12, 18] as [CGFloat] {
                for (dx, dy) in [(drift, 0), (-drift, 0), (0, drift), (0, -drift)] {
                    point(app, x: 146, chartY: slab.y).press(
                        forDuration: 0.05,
                        thenDragTo: point(app, x: 146 + dx, chartY: slab.y + dy),
                        withVelocity: .slow,
                        thenHoldForDuration: 0
                    )
                    expectReadout(app, startsWith: slab.name)
                    tapOutside(app)
                    expectReadout(app, startsWith: "Per month")
                }
            }
        }
    }

    /// A long press is not a tap, and a swipe pages without picking; neither leaves a
    /// start behind for the next tap.
    func testHoldsAndSwipesOnTheCubePickNothing() {
        let app = launch("category")
        point(app, x: 146, chartY: 148).press(forDuration: 0.5)
        expectReadout(app, startsWith: "Software")
        tapOutside(app)
        expectReadout(app, startsWith: "Per month")
        point(app, x: 146, chartY: 148).press(forDuration: 0.9)
        expectReadout(app, startsWith: "Per month")
        point(app, x: 146, chartY: 254).tap()
        expectReadout(app, startsWith: "AI tools")
        tapOutside(app)

        swipe(app, fromX: 260, toX: 60, chartY: 148)
        XCTAssertTrue(app.buttons["Months"].firstMatch.waitForSelected())
        expectReadout(app, startsWith: "Per month")
        app.buttons["Category"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Category"].firstMatch.waitForSelected())
        XCTAssertTrue(app.descendants(matching: .any)["home-rail"].waitForLabel("Categories"))
        expectReadout(app, startsWith: "Per month")
        point(app, x: 146, chartY: 191).tap()
        expectReadout(app, startsWith: "Fitness")
    }

    /// The ring's right side is the ring's, up to its edge; the rail starts past it.
    func testTheRingsRightEdgeAndTheRailBesideIt() {
        let app = launch()
        app.buttons["Subscriptions"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Subscriptions"].firstMatch.waitForSelected())
        let rail = app.descendants(matching: .any)["home-rail"]
        let none = "14 subscriptions, none selected"
        XCTAssertTrue(rail.waitForValue(none))
        func isGym() -> Bool { rail.waitUntil(NSPredicate(format: "value BEGINSWITH %@", "Gym Plus")) }

        // Past x 318 and at its very edge, then on the part that has grown: it stays.
        for x in [322, 337] as [CGFloat] {
            point(app, x: x, chartY: 190).tap()
            XCTAssertTrue(isGym(), "x \(x): \(rail.value ?? "")")
            point(app, x: 201, chartY: 186).tap()
            XCTAssertTrue(rail.waitForValue(none))
        }
        point(app, x: 330, chartY: 190).tap()
        XCTAssertTrue(isGym(), "x 330: \(rail.value ?? "")")
        point(app, x: 347, chartY: 190).tap()
        XCTAssertTrue(isGym(), "x 347: \(rail.value ?? "")")

        // From just inside the strip it is the rail: the scrub clears on lifting, over the
        // tap before it.
        point(app, x: 352, chartY: 160).press(
            forDuration: 0.1, thenDragTo: point(app, x: 352, chartY: 290), withVelocity: .slow, thenHoldForDuration: 0.5
        )
        XCTAssertTrue(rail.waitForValue(none))

        // And it stays the rail's when the finger drifts left over the ring.
        point(app, x: 330, chartY: 190).tap()
        XCTAssertTrue(isGym())
        point(app, x: 356, chartY: 180).press(
            forDuration: 0.1, thenDragTo: point(app, x: 280, chartY: 290), withVelocity: .slow, thenHoldForDuration: 0.5
        )
        XCTAssertTrue(rail.waitForValue(none))
        XCTAssertTrue(app.buttons["Subscriptions"].firstMatch.isSelected)

        // A swipe from the ring's right edge changes chart.
        swipe(app, fromX: 325, toX: 90, chartY: 190)
        XCTAssertTrue(app.buttons["Category"].firstMatch.waitForSelected())
    }

    /// The ring's inner arcs pick their category; segments, the rail and a tap outside
    /// replace or clear it.
    func testArcsPickTheirCategory() {
        let app = launch()
        let rail = app.descendants(matching: .any)["home-rail"]
        let none = "14 subscriptions, none selected"
        XCTAssertTrue(rail.waitForValue(none))
        func reads(_ prefix: String, line: UInt = #line) {
            let expected = NSPredicate { _, _ in (rail.value as? String)?.hasPrefix(prefix) == true }
            let wait = XCTNSPredicateExpectation(predicate: expected, object: nil)
            XCTAssertEqual(XCTWaiter().wait(for: [wait], timeout: 3), .completed, rail.value as? String ?? "", line: line)
        }
        func onRing(_ degrees: Double, _ radius: Double) -> XCUICoordinate {
            let angle = degrees * .pi / 180
            return point(app, x: 201 + radius * sin(angle), chartY: 186 - radius * cos(angle))
        }
        // The middle of Fitness & health's arc, and of Cloud storage's, 9 degrees wide: on
        // the arc, and inside it.
        for radius in [93.0, 80] {
            onRing(95, radius).tap()
            reads("Fitness & health, ")
            XCTAssertTrue((rail.value as? String)?.hasSuffix("of total, 3 subscriptions") == true, rail.value as? String ?? "")
            onRing(4.5, radius).tap()
            reads("Cloud storage, ")
        }
        // It stays, and the readout keeps the average.
        reads("Cloud storage, ")
        expectReadout(app, startsWith: "Per month")
        // Its own arc again clears it.
        onRing(4.5, 93).tap()
        XCTAssertTrue(rail.waitForValue(none))

        // A segment replaces it, an arc replaces that, and the centre clears.
        onRing(95, 93).tap()
        reads("Fitness & health, ")
        onRing(270, 120).tap()
        reads("Chat Assistant")
        onRing(95, 93).tap()
        reads("Fitness & health, ")
        onRing(270, 60).tap()
        XCTAssertTrue(rail.waitForValue(none))

        // A scrub replaces it, and clears on lifting.
        onRing(95, 93).tap()
        reads("Fitness & health, ")
        point(app, x: 384, chartY: 160).press(
            forDuration: 0.1, thenDragTo: point(app, x: 384, chartY: 300), withVelocity: .slow, thenHoldForDuration: 0.5
        )
        XCTAssertTrue(rail.waitForValue(none))

        // A swipe that starts on an arc changes chart, and the pick is gone on return.
        onRing(270, 93).tap()
        reads("AI tools, ")
        swipe(app, fromX: 285, toX: 60, chartY: 186)
        XCTAssertTrue(app.buttons["Category"].firstMatch.waitForSelected())
        app.buttons["Subscriptions"].firstMatch.tap()
        XCTAssertTrue(rail.waitForValue(none))
    }

    /// Cancels a subscription in All, and comes back to Home.
    private func cancel(_ app: XCUIApplication, _ name: String) {
        app.tabBars.buttons["All"].firstMatch.tap()
        let row = app.buttons.matching(NSPredicate(format: "label == %@", name)).firstMatch
        // From wherever the list was left: the top, then down.
        if !row.exists || !row.isHittable { for _ in 0..<2 { app.swipeDown(velocity: .fast) } }
        for _ in 0..<8 where !row.exists || !row.isHittable { app.swipeUp(velocity: .slow) }
        row.tap()
        XCTAssertTrue(app.buttons["detail-edit"].waitForExistence(timeout: 3))
        app.buttons["detail-more"].tap()
        XCTAssertTrue(app.buttons["panel-Mark as cancelled…"].waitForExistence(timeout: 3))
        app.buttons["panel-Mark as cancelled…"].tap()
        XCTAssertTrue(app.buttons["cancel-confirm"].waitForExistence(timeout: 3))
        app.buttons["cancel-confirm"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["detail-readout"].waitUntil(NSPredicate(format: "label CONTAINS %@", "Cancelled")))
        app.buttons["detail-close"].tap()
        XCTAssertTrue(app.buttons["detail-close"].waitForNonExistence(timeout: 3))
        // Scrolling minimised the bar: its one tab opens it.
        let home = app.tabBars.buttons["Home"].firstMatch
        if !home.exists { app.tabBars.buttons["All"].firstMatch.tap() }
        XCTAssertTrue(home.waitForExistence(timeout: 3))
        home.tap()
        XCTAssertTrue(app.descendants(matching: .any)["home-readout"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.state, .runningForeground)
    }

    /// A library that shrinks under a pick: it follows its subscription, and clears with it.
    func testAPickOnSubsFollowsTheLibrary() {
        let app = launch(fixture: "many")
        let rail = app.descendants(matching: .any)["home-rail"]
        XCTAssertTrue(rail.waitForExistence(timeout: 3))
        let selected = NSPredicate(format: "value BEGINSWITH %@", "AI tools 2, ")
        // The last tick of all: the segment that ends at twelve o'clock.
        let angle = 345 * Double.pi / 180
        point(app, x: 201 + 120 * sin(angle), chartY: 186 - 120 * cos(angle)).tap()
        XCTAssertTrue(rail.waitUntil(selected), rail.value as? String ?? "")
        // One before it goes: it is still the one picked.
        cancel(app, "Cloud storage 1")
        XCTAssertTrue(rail.waitUntil(selected), rail.value as? String ?? "")
        // It goes itself.
        cancel(app, "AI tools 2")
        XCTAssertTrue(rail.waitForValue("17 subscriptions, none selected"), rail.value as? String ?? "")
    }

    func testAPickOnCategoryFollowsTheLibrary() {
        let app = launch("category", fixture: "twelve")
        XCTAssertTrue(app.descendants(matching: .any)["home-rail"].waitForLabel("Categories"))
        // The top slab, a category with a single subscription.
        point(app, x: 201, chartY: 60).tap()
        expectReadout(app, startsWith: "Other")
        cancel(app, "Cloud storage 1")
        expectReadout(app, startsWith: "Other")
        cancel(app, "Other")
        expectReadout(app, startsWith: "Per month")
        // Nothing is left lit behind the readout: a tap picks as from rest.
        point(app, x: 201, chartY: 60).tap()
        expectReadout(app, startsWith: "Cloud storage")
    }

    func testMonthsTapsScrubsAndPaging() {
        let app = launch()
        app.buttons["Months"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Months"].firstMatch.waitForSelected())

        // A tap on August's column picks the shared month: pill and card follow.
        point(app, x: 260, chartY: 250).tap()
        expectReadout(app, startsWith: TestDay.full(7))
        expectMonth(app, 7)

        // Empty space above the columns unlights it; pill and card keep August.
        point(app, x: 148, chartY: 60).tap()
        expectReadout(app, startsWith: "Per month")
        expectMonth(app, 7)

        // A scrub from January to June, held, then lifted: June stays, on the pill too.
        point(app, x: 64, chartY: 250).press(
            forDuration: 0.1,
            thenDragTo: point(app, x: 204, chartY: 250),
            withVelocity: .slow,
            thenHoldForDuration: Self.hold
        )
        expectReadout(app, startsWith: TestDay.full(5))
        expectMonth(app, 5)

        // A drag along the letters scrubs too.
        point(app, x: 92, chartY: 328).press(
            forDuration: 0.1,
            thenDragTo: point(app, x: 148, chartY: 328),
            withVelocity: .slow,
            thenHoldForDuration: 0.5
        )
        expectReadout(app, startsWith: TestDay.full(3))
        point(app, x: 204, chartY: 250).tap()
        expectReadout(app, startsWith: TestDay.full(5))

        // A quick flick to the right only scrubs: the year stays.
        flickBack(app)
        XCTAssertTrue(app.descendants(matching: .any)["home-months"].label.hasSuffix("\(TestDay.year)"))
        point(app, x: 204, chartY: 250).tap()
        expectReadout(app, startsWith: TestDay.full(5))

        // The previous year button shows last year at rest: nothing is lit, and pill
        // and card keep June.
        let previous = app.buttons["home-months-previous-year"]
        let next = app.buttons["home-months-next-year"]
        XCTAssertEqual(previous.label, "Previous year, \(TestDay.year - 1)")
        previous.tap()
        expectReadout(app, startsWith: "Per month")
        expectMonth(app, 5)
        let months = app.descendants(matching: .any)["home-months"]
        XCTAssertTrue(months.waitUntil(NSPredicate(format: "label ENDSWITH %@", "\(TestDay.year - 1)")))
        XCTAssertTrue(months.waitForValue("None selected"))
        XCTAssertTrue(app.buttons["Months"].firstMatch.isSelected)

        // The record starts in August 2025, so June has only its letter.
        point(app, x: 204, chartY: 328).tap()
        expectReadout(app, startsWith: TestDay.full(5, TestDay.year - 1))
        tapOutside(app)
        expectReadout(app, startsWith: "Per month")
        expectMonth(app, 5, TestDay.year - 1)
        XCTAssertTrue(months.waitUntil(NSPredicate(format: "label ENDSWITH %@", "\(TestDay.year - 1)")))

        // Next goes on past this year to next year's forecast, and stops there.
        next.tap()
        XCTAssertTrue(months.waitUntil(NSPredicate(format: "label ENDSWITH %@", "\(TestDay.year)")))
        XCTAssertEqual(next.label, "Next year, \(TestDay.year + 1)")
        next.tap()
        XCTAssertTrue(months.waitUntil(NSPredicate(format: "label ENDSWITH %@", "\(TestDay.year + 1)")))
        XCTAssertFalse(next.isEnabled)
        previous.tap()

        // The pill still opens in the picked month’s year, independent of the chart.
        app.descendants(matching: .any)["home-month"].firstMatch.tap()
        let panelYear = app.descendants(matching: .any)["month-panel-year"].firstMatch
        XCTAssertTrue(panelYear.waitForLabel(String(TestDay.year - 1)))
        app.buttons["Next year"].tap()
        XCTAssertTrue(panelYear.waitForLabel(String(TestDay.year)))
        app.buttons[TestDay.full(8)].tap()
        expectReadout(app, startsWith: TestDay.full(8))
        expectMonth(app, 8)
    }

    func testMonthsEmptySpaceSwipesBetweenCharts() {
        let app = launch()
        let readout = app.descendants(matching: .any)["home-readout"]
        app.buttons["Months"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Months"].firstMatch.waitForSelected())
        let months = app.descendants(matching: .any)["home-months"]
        let currentYear = NSPredicate(format: "label ENDSWITH %@", "\(TestDay.year)")
        XCTAssertTrue(months.waitUntil(currentYear))

        // From above the bars, a fast swipe goes back to Category, in the same year.
        swipe(app, fromX: 80, toX: 300, chartY: 40)
        XCTAssertTrue(app.buttons["Category"].firstMatch.waitForSelected())
        readout.swipeLeft()
        XCTAssertTrue(app.buttons["Months"].firstMatch.waitForSelected())
        XCTAssertTrue(months.waitUntil(currentYear))

        // From just above a short bar too: January's.
        swipe(app, fromX: 64, toX: 290, chartY: 150)
        XCTAssertTrue(app.buttons["Category"].firstMatch.waitForSelected())
        readout.swipeLeft()
        XCTAssertTrue(app.buttons["Months"].firstMatch.waitForSelected())
        XCTAssertTrue(months.waitUntil(currentYear))

        // From a column, the same drag scrubs instead and stays on Months.
        point(app, x: 64, chartY: 250).press(
            forDuration: 0.1,
            thenDragTo: point(app, x: 204, chartY: 250),
            withVelocity: .slow,
            thenHoldForDuration: 0.5
        )
        XCTAssertTrue(app.buttons["Months"].firstMatch.isSelected)
        expectReadout(app, startsWith: TestDay.full(5))

        // The left gutter swipes back to Category.
        swipe(app, fromX: 30, toX: 260, chartY: 220)
        XCTAssertTrue(app.buttons["Category"].firstMatch.waitForSelected())
    }

    func testChangingChartsClearsThePickAndKeepsTheSharedMonth() {
        let app = launch("category")
        point(app, x: 146, chartY: 254).tap()
        expectReadout(app, startsWith: "AI tools")

        app.buttons["Months"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Months"].firstMatch.waitForSelected())
        point(app, x: 204, chartY: 328).tap()
        expectReadout(app, startsWith: TestDay.full(5))
        expectMonth(app, 5)

        app.buttons["Category"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Category"].firstMatch.waitForSelected())
        expectReadout(app, startsWith: "Per month")
        expectMonth(app, 5)

        app.buttons["Months"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Months"].firstMatch.waitForSelected())
        XCTAssertTrue(app.descendants(matching: .any)["home-months"].waitForValue("None selected"))
        expectReadout(app, startsWith: "Per month")
        expectMonth(app, 5)

        // A tap outside keeps it too.
        tapOutside(app)
        expectMonth(app, 5)
    }

    /// A fast sideways drag at `chartY`.
    private func swipe(_ app: XCUIApplication, fromX: CGFloat, toX: CGFloat, chartY: CGFloat) {
        point(app, x: fromX, chartY: chartY).press(
            forDuration: 0.05,
            thenDragTo: point(app, x: toX, chartY: chartY),
            withVelocity: .fast,
            thenHoldForDuration: 0
        )
    }

    func testPillOnCategoryMovesOnlyTheCard() {
        let app = launch("category")

        // On Category the pill moves the card; the readout stays the average.
        pickFromPill(app, TestDay.full(7))
        expectMonth(app, 7)
        expectReadout(app, startsWith: "Per month")

        // On to Months: the month stays on pill and card, with no column lit.
        app.buttons["Months"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Months"].firstMatch.waitForSelected())
        expectMonth(app, 7)
        expectReadout(app, startsWith: "Per month")

        // There, a tap outside keeps it: only the pill changes the month.
        tapOutside(app)
        expectMonth(app, 7)
    }

    func testMonthPanel() {
        let app = launch("category")
        let panel = app.descendants(matching: .any)["month-panel"]
        let year = app.descendants(matching: .any)["month-panel-year"]
        let pill = app.descendants(matching: .any)["home-month"].firstMatch

        // It opens over a tapped slab, on this month, with room for a finger.
        point(app, x: 146, chartY: 254).tap()
        expectReadout(app, startsWith: "AI tools")
        pill.tap()
        XCTAssertTrue(panel.waitForExistence(timeout: 3))
        XCTAssertEqual(year.label, "\(TestDay.year)")
        XCTAssertTrue(app.buttons[TestDay.full(TestDay.month)].isSelected)
        XCTAssertFalse(app.buttons["This month"].isEnabled)
        // It is modal: nothing behind it can be reached.
        XCTAssertFalse(app.descendants(matching: .any)["home-readout"].isHittable)
        XCTAssertFalse(app.tabBars.buttons["Calendar"].isHittable)
        for name in ["Previous year", "Next year", "This month", TestDay.full(2)] {
            let frame = app.buttons[name].frame
            XCTAssertGreaterThanOrEqual(frame.height, 43.9, name)
            XCTAssertGreaterThanOrEqual(frame.width, 43.9, name)
        }

        // A tap outside only closes it: the slab stays picked.
        tapOutside(app)
        XCTAssertTrue(panel.waitForNonExistence(timeout: 3))
        expectReadout(app, startsWith: "AI tools")

        // Over the tab bar too: it closes, and Home stays.
        pill.tap()
        XCTAssertTrue(panel.waitForExistence(timeout: 3))
        app.tabBars.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5)).tap()
        XCTAssertTrue(panel.waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.tabBars.buttons["Home"].firstMatch.isSelected)
        expectReadout(app, startsWith: "AI tools")

        // Its years end where Months does, and its months where the record begins.
        pill.tap()
        app.buttons["Next year"].tap()
        XCTAssertEqual(year.label, "\(TestDay.year + 1)")
        XCTAssertFalse(app.buttons["Next year"].isEnabled)
        let first = TestDay.firstYear, firstMonth = TestDay.full(7, first)
        for _ in first...TestDay.year { app.buttons["Previous year"].tap() }
        XCTAssertEqual(year.label, "\(first)")
        XCTAssertFalse(app.buttons["Previous year"].isEnabled)
        XCTAssertFalse(app.buttons[TestDay.full(6, first)].isEnabled)
        XCTAssertTrue(app.buttons[firstMonth].isEnabled)

        // On Category, picking moves the card and leaves the slab picked.
        app.buttons[firstMonth].tap()
        XCTAssertTrue(panel.waitForNonExistence(timeout: 3))
        expectMonth(app, 7, first)
        expectReadout(app, startsWith: "AI tools")

        // On Months, it lights the column and turns to its year.
        app.buttons["Months"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Months"].firstMatch.waitForSelected())
        pill.tap()
        XCTAssertTrue(app.buttons[firstMonth].isSelected)
        for _ in first..<TestDay.year { app.buttons["Next year"].tap() }
        let other = TestDay.month == 2 ? 3 : 2
        app.buttons[TestDay.full(other)].tap()
        expectReadout(app, startsWith: TestDay.full(other))
        expectMonth(app, other)
        XCTAssertTrue(app.descendants(matching: .any)["home-months"].label.hasSuffix("\(TestDay.year)"))

        // And back.
        pill.tap()
        app.buttons["This month"].tap()
        expectReadout(app, startsWith: TestDay.full(TestDay.month))
        expectMonth(app, TestDay.month)
    }

    // MARK: Shared month

    /// Waits for the pill and the card to name `month`; the card adds a year that is not
    /// this one.
    private func expectMonth(_ app: XCUIApplication, _ index: Int, _ year: Int = TestDay.year, file: StaticString = #filePath, line: UInt = #line) {
        let month = TestDay.short(index, year)
        let card = (year == TestDay.year ? TestDay.name(index) : TestDay.full(index, year)) + ","
        let pill = app.descendants(matching: .any)["home-month"]
        let named = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Month, \(month)"), object: pill)
        XCTAssertEqual(XCTWaiter().wait(for: [named], timeout: 3), .completed, "Pill: \(pill.label)", file: file, line: line)
        let cardElement = app.descendants(matching: .any)["home-card"]
        let shows = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label BEGINSWITH %@", card), object: cardElement)
        XCTAssertEqual(XCTWaiter().wait(for: [shows], timeout: 3), .completed, "Card: \(cardElement.label)", file: file, line: line)
    }

    private func pickFromPill(_ app: XCUIApplication, _ item: String) {
        app.descendants(matching: .any)["home-month"].firstMatch.tap()
        let choice = app.buttons[item].firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 3), "No \(item) in the month panel")
        choice.tap()
    }

    /// A quick flick to the right across the columns.
    private func flickBack(_ app: XCUIApplication) {
        point(app, x: 90, chartY: 250).press(
            forDuration: 0.05,
            thenDragTo: point(app, x: 360, chartY: 250),
            withVelocity: XCUIGestureVelocity(3000),
            thenHoldForDuration: 0
        )
    }

    func testShortVerticalDriftStillPicksWhereTheTapBegan() {
        let app = launch()
        let rail = app.descendants(matching: .any)["home-rail"]
        XCTAssertTrue(rail.waitForValue("14 subscriptions, none selected"))
        point(app, x: 80, chartY: 186).press(
            forDuration: 0.1, thenDragTo: point(app, x: 80, chartY: 201),
            withVelocity: .slow, thenHoldForDuration: 0.05
        )
        XCTAssertTrue(rail.waitUntil(NSPredicate(format: "value BEGINSWITH %@", "Chat Assistant")))
    }

    func testTiltedRingReadoutDismissesTheRaisedFrontSegment() {
        let app = launch()
        let rail = app.descendants(matching: .any)["home-rail"]
        XCTAssertTrue(rail.waitForValue("14 subscriptions, none selected"))
        point(app, x: 80, chartY: 186).press(
            forDuration: 0.1, thenDragTo: point(app, x: 80, chartY: 296),
            withVelocity: .slow, thenHoldForDuration: 0.1
        )
        // This is the front roof in 3D and empty space in 2D.
        point(app, x: 201, chartY: 227).tap()
        XCTAssertTrue(rail.waitUntil(NSPredicate(format: "value BEGINSWITH %@", "Chat Assistant")))
        point(app, x: 201, chartY: 202).tap()
        XCTAssertTrue(rail.waitForValue("14 subscriptions, none selected"))
    }

    func testSubsTapAndSwipesBetweenCharts() {
        let app = launch()
        let readout = app.descendants(matching: .any)["home-readout"]

        // A tap on the ring's big segment (Chat Assistant, at nine o'clock) selects it.
        let rail = app.descendants(matching: .any)["home-rail"]
        XCTAssertTrue(rail.waitForExistence(timeout: 3))
        point(app, x: 80, chartY: 186).tap()
        XCTAssertTrue(rail.waitUntil(NSPredicate(format: "value BEGINSWITH %@", "Chat Assistant")), rail.value as? String ?? "")

        // A scrub on its rail, lifted, clears that tap as well.
        point(app, x: 384, chartY: 160).press(
            forDuration: 0.1,
            thenDragTo: point(app, x: 384, chartY: 300),
            withVelocity: .slow,
            thenHoldForDuration: 0.5
        )
        XCTAssertTrue(rail.waitForValue("14 subscriptions, none selected"))
        point(app, x: 80, chartY: 186).tap()
        XCTAssertTrue((rail.value as? String)?.hasPrefix("Chat Assistant") == true)

        // The ring's empty centre counts as outside.
        point(app, x: 201, chartY: 186).tap()
        XCTAssertEqual(rail.value as? String, "14 subscriptions, none selected")

        // A swipe goes on to Category; switching chart clears any selection.
        point(app, x: 80, chartY: 186).tap()
        readout.swipeLeft()
        XCTAssertTrue(app.buttons["Category"].firstMatch.waitForSelected())
        expectReadout(app, startsWith: "Per month")

        // On Category, a swipe across the cube pages too.
        XCTAssertTrue(rail.waitForLabel("Categories"))
        swipe(app, fromX: 260, toX: 60, chartY: 120)
        XCTAssertTrue(app.buttons["Months"].firstMatch.waitForSelected())
        app.buttons["Subscriptions"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Subscriptions"].firstMatch.waitForSelected())
        XCTAssertEqual(rail.value as? String, "14 subscriptions, none selected")
    }
}

/// The + opens the editor without leaving the tab. Scrolling All minimises and restores the bar.
@MainActor
final class TabBarUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    func testTabBarAddAndAttention() {
        // Keep both swipes well away from the bottom of the list on every screen size.
        let app = TestDay.launch(["-fixture", "hundred"])
        let home = app.tabBars.buttons["Home"].firstMatch
        XCTAssertTrue(home.waitForExistence(timeout: 10))
        XCTAssertTrue(home.isSelected)

        let add = app.buttons["Add subscription"].firstMatch
        XCTAssertTrue(add.exists)

        // The + opens the editor and the bar stays on Home.
        add.tap()
        XCTAssertTrue(app.staticTexts["form-title"].waitForExistence(timeout: 3))
        XCTAssertEqual(app.staticTexts["form-title"].label, "New subscription")
        app.buttons["form-close"].tap()
        XCTAssertTrue(home.waitForSelected(timeout: 5))
        XCTAssertFalse(app.staticTexts["form-title"].exists)

        let all = app.tabBars.buttons["All"].firstMatch
        all.tap()
        let list = app.scrollViews["subscriptions-list"]
        XCTAssertTrue(list.waitForExistence(timeout: 10))
        XCTAssertTrue(all.waitForSelected())

        let calendar = app.tabBars.buttons["Calendar"].firstMatch
        XCTAssertTrue(calendar.exists)
        list.swipeUp(velocity: .slow)
        XCTAssertTrue(calendar.waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.buttons["All"].firstMatch.exists)

        // A matching slow swipe can stop just short of the top with the bar still collapsed.
        list.swipeDown(velocity: .fast)
        XCTAssertTrue(calendar.waitForExistence(timeout: 3))
        XCTAssertTrue(add.waitForExistence(timeout: 3))
    }
}
