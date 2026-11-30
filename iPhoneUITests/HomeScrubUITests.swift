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
    static func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-today", text]
        app.launch()
        return app
    }
}

/// Drives Home with real touches: taps that select and last, rail scrubs that clear when
/// the finger lifts, Months scrubs that stay, taps outside that dismiss, and swipes
/// between the charts. Each held gesture can be caught from outside with `xcrun simctl io booted screenshot`.
///
/// Positions are in points on a 402 pt wide iPhone (17 Pro): the chart's top edge sits
/// at 232 pt and the rail at x 384. The library is the board's sample (14
/// subscriptions; AI tools is the biggest category, ChatGPT Plus its biggest item).
@MainActor
final class HomeScrubUITests: XCTestCase {
    private static let chartTop: CGFloat = 232
    private static let hold: TimeInterval = 2

    override func setUp() {
        continueAfterFailure = false
    }

    private func point(_ app: XCUIApplication, x: CGFloat, chartY: CGFloat) -> XCUICoordinate {
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: Self.chartTop + chartY))
    }

    private func readout(_ app: XCUIApplication) -> String {
        app.descendants(matching: .any)["home-readout"].label
    }

    /// Waits for the readout to start with `prefix`.
    private func expectReadout(_ app: XCUIApplication, startsWith prefix: String, file: StaticString = #filePath, line: UInt = #line) {
        let element = app.descendants(matching: .any)["home-readout"]
        let predicate = NSPredicate(format: "label BEGINSWITH %@", prefix)
        let found = XCTNSPredicateExpectation(predicate: predicate, object: element)
        XCTAssertEqual(XCTWaiter().wait(for: [found], timeout: 3), .completed, "Readout: \(element.label)", file: file, line: line)
    }

    /// Taps the month card: outside every chart.
    private func tapOutside(_ app: XCUIApplication) {
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 200, dy: 700)).tap()
    }

    private func launch() -> XCUIApplication {
        let app = TestDay.launch()
        XCTAssertTrue(app.descendants(matching: .any)["home-readout"].waitForExistence(timeout: 10))
        expectReadout(app, startsWith: "Per month")
        return app
    }

    func testCategoryTapsAndScrubs() {
        let app = launch()

        // VoiceOver reads the rail as one adjustable element.
        let rail = app.descendants(matching: .any)["home-rail"]
        XCTAssertTrue(rail.exists)
        XCTAssertEqual(rail.label, "Subscriptions")
        XCTAssertEqual(rail.value as? String, "14 subscriptions, none selected")

        // A tap on the bottom slab picks AI tools and its biggest subscription.
        point(app, x: 146, chartY: 254).tap()
        expectReadout(app, startsWith: "AI tools")
        XCTAssertTrue(readout(app).contains("ChatGPT Plus"))

        // A tap on the split slab's second piece picks Claude Max.
        sleep(1)
        point(app, x: 216, chartY: 295).tap()
        expectReadout(app, startsWith: "AI tools")
        XCTAssertTrue(readout(app).contains("Claude Max"), readout(app))

        // That tap is still there a moment later; taps last.
        sleep(1)
        XCTAssertTrue(readout(app).contains("Claude Max"), readout(app))

        // A scrub down the rail, then lifted: back to rest, over the earlier tap.
        point(app, x: 384, chartY: 144).press(
            forDuration: 0.1,
            thenDragTo: point(app, x: 384, chartY: 279),
            withVelocity: .slow,
            thenHoldForDuration: Self.hold
        )
        expectReadout(app, startsWith: "Per month")
        XCTAssertEqual(rail.value as? String, "14 subscriptions, none selected")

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

    /// The sample's slabs, bottom to top, with the middle of each one's left face at
    /// x 146.
    private static let slabs: [(name: String, y: CGFloat)] = [
        ("AI tools", 254), ("Fitness", 191), ("Utilities", 168), ("Software", 148), ("Security", 130), ("Cloud storage", 115),
    ]

    func testEverySlabPicksItself() {
        let app = launch()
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
        let app = launch()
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
        let app = launch()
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
        let app = launch()
        point(app, x: 146, chartY: 148).press(forDuration: 0.5)
        expectReadout(app, startsWith: "Software")
        tapOutside(app)
        expectReadout(app, startsWith: "Per month")
        point(app, x: 146, chartY: 148).press(forDuration: 0.9)
        sleep(1)
        expectReadout(app, startsWith: "Per month")
        point(app, x: 146, chartY: 254).tap()
        expectReadout(app, startsWith: "AI tools")
        tapOutside(app)

        swipe(app, fromX: 260, toX: 60, chartY: 148)
        XCTAssertTrue(app.buttons["Months"].firstMatch.waitForSelected())
        expectReadout(app, startsWith: "Per month")
        app.buttons["Category"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Category"].firstMatch.waitForSelected())
        sleep(1)
        expectReadout(app, startsWith: "Per month")
        point(app, x: 146, chartY: 191).tap()
        expectReadout(app, startsWith: "Fitness")
    }

    /// The ring's right side is the ring's, up to its edge; the rail starts past it.
    func testTheRingsRightEdgeAndTheRailBesideIt() {
        let app = launch()
        app.buttons["Subscriptions"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Subscriptions"].firstMatch.waitForSelected())
        sleep(2)
        let rail = app.descendants(matching: .any)["home-rail"]
        let none = "14 subscriptions, none selected"
        func isBasicFit() -> Bool { (rail.value as? String)?.hasPrefix("Basic-Fit") == true }

        // Past x 318 and at its very edge, then on the part that has grown: it stays.
        for x in [322, 337] as [CGFloat] {
            point(app, x: x, chartY: 190).tap()
            XCTAssertTrue(isBasicFit(), "x \(x): \(rail.value ?? "")")
            sleep(1)
            XCTAssertTrue(isBasicFit())
            point(app, x: 201, chartY: 186).tap()
            XCTAssertTrue(rail.waitForValue(none))
        }
        point(app, x: 330, chartY: 190).tap()
        sleep(1)
        point(app, x: 347, chartY: 190).tap()
        sleep(1)
        XCTAssertTrue(isBasicFit())

        // From just inside the strip it is the rail: the scrub clears on lifting, over the
        // tap before it.
        point(app, x: 352, chartY: 160).press(
            forDuration: 0.1, thenDragTo: point(app, x: 352, chartY: 290), withVelocity: .slow, thenHoldForDuration: 0.5
        )
        XCTAssertTrue(rail.waitForValue(none))

        // And it stays the rail's when the finger drifts left over the ring.
        point(app, x: 330, chartY: 190).tap()
        XCTAssertTrue(isBasicFit())
        point(app, x: 356, chartY: 180).press(
            forDuration: 0.1, thenDragTo: point(app, x: 280, chartY: 290), withVelocity: .slow, thenHoldForDuration: 0.5
        )
        XCTAssertTrue(rail.waitForValue(none))
        XCTAssertTrue(app.buttons["Subscriptions"].firstMatch.isSelected)

        // A swipe from the ring's right edge changes chart.
        swipe(app, fromX: 325, toX: 398, chartY: 190)
        XCTAssertTrue(app.buttons["Months"].firstMatch.waitForSelected())
    }

    func testMonthsTapsScrubsAndPaging() {
        let app = launch()
        app.buttons["Months"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Months"].firstMatch.waitForSelected())

        // A tap on August's column picks the shared month: pill and card follow.
        point(app, x: 260, chartY: 250).tap()
        expectReadout(app, startsWith: TestDay.full(7))
        expectMonth(app, 7)
        sleep(1)
        expectReadout(app, startsWith: TestDay.full(7))

        // Empty space above the columns dismisses, back to this month.
        point(app, x: 148, chartY: 60).tap()
        expectReadout(app, startsWith: "Per month")
        expectMonth(app, TestDay.month)

        // A scrub from January to June, held, then lifted: June stays, on the pill too.
        point(app, x: 64, chartY: 250).press(
            forDuration: 0.1,
            thenDragTo: point(app, x: 204, chartY: 250),
            withVelocity: .slow,
            thenHoldForDuration: Self.hold
        )
        expectReadout(app, startsWith: TestDay.full(5))
        expectMonth(app, 5)

        // A drag along the letters and footer scrubs too.
        point(app, x: 92, chartY: 345).press(
            forDuration: 0.1,
            thenDragTo: point(app, x: 148, chartY: 345),
            withVelocity: .slow,
            thenHoldForDuration: 0.5
        )
        expectReadout(app, startsWith: TestDay.full(3))
        point(app, x: 204, chartY: 250).tap()
        expectReadout(app, startsWith: TestDay.full(5))

        // A quick flick to the right pages back a year and keeps June, lit.
        flickBack(app)
        expectReadout(app, startsWith: TestDay.full(5, TestDay.year - 1))
        expectMonth(app, 5, TestDay.year - 1)
        XCTAssertTrue(app.descendants(matching: .any)["home-months"].label.hasSuffix("\(TestDay.year - 1)"))
        XCTAssertTrue(app.buttons["Months"].firstMatch.isSelected)

        // A tap on the card returns everything to this month.
        tapOutside(app)
        expectReadout(app, startsWith: "Per month")
        expectMonth(app, TestDay.month)
        XCTAssertTrue(app.descendants(matching: .any)["home-months"].label.hasSuffix("\(TestDay.year)"))

        // With nothing lit, a flick pages from this month's place, a year back.
        flickBack(app)
        expectReadout(app, startsWith: TestDay.full(TestDay.month, TestDay.year - 1))
        expectMonth(app, TestDay.month, TestDay.year - 1)
        tapOutside(app)

        // The pill picks a month too, and lights its column.
        pickFromPill(app, TestDay.full(8))
        expectReadout(app, startsWith: TestDay.full(8))
        expectMonth(app, 8)
    }

    func testMonthsEmptySpaceSwipesBetweenCharts() {
        let app = launch()
        let readout = app.descendants(matching: .any)["home-readout"]
        readout.swipeLeft()
        XCTAssertTrue(app.buttons["Months"].firstMatch.waitForSelected())
        sleep(1)

        // From above the bars, a fast swipe moves on to Subs, in the same year.
        swipe(app, fromX: 300, toX: 80, chartY: 40)
        XCTAssertTrue(app.buttons["Subscriptions"].firstMatch.waitForSelected())
        readout.swipeRight()
        XCTAssertTrue(app.buttons["Months"].firstMatch.waitForSelected())
        sleep(1)
        XCTAssertTrue(app.descendants(matching: .any)["home-months"].label.hasSuffix("\(TestDay.year)"))

        // From just above a short bar too: November's, beside August's tall one.
        swipe(app, fromX: 344, toX: 120, chartY: 150)
        XCTAssertTrue(app.buttons["Subscriptions"].firstMatch.waitForSelected())
        readout.swipeRight()
        XCTAssertTrue(app.buttons["Months"].firstMatch.waitForSelected())
        sleep(1)

        // From a column, the same drag scrubs instead and stays on Months.
        point(app, x: 344, chartY: 250).press(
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
        let app = launch()

        // On Category the pill moves the card; the readout stays the average.
        pickFromPill(app, TestDay.full(7))
        expectMonth(app, 7)
        expectReadout(app, startsWith: "Per month")

        // On to Months: the month stays on pill and card, with no column lit.
        app.buttons["Months"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Months"].firstMatch.waitForSelected())
        expectMonth(app, 7)
        expectReadout(app, startsWith: "Per month")

        // There, a tap outside returns to this month.
        tapOutside(app)
        expectMonth(app, TestDay.month)
    }

    func testMonthPanel() {
        let app = launch()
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
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 165, dy: 822)).tap()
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

    /// A quick flick to the right across the columns: back a year.
    private func flickBack(_ app: XCUIApplication) {
        point(app, x: 90, chartY: 250).press(
            forDuration: 0.05,
            thenDragTo: point(app, x: 360, chartY: 250),
            withVelocity: XCUIGestureVelocity(3000),
            thenHoldForDuration: 0
        )
        sleep(1)
    }

    func testSubsTapAndSwipesBetweenCharts() {
        let app = launch()
        let readout = app.descendants(matching: .any)["home-readout"]

        // A swipe left on the readout moves to Months, then to Subs.
        readout.swipeLeft()
        XCTAssertTrue(app.buttons["Months"].firstMatch.waitForSelected())
        readout.swipeLeft()
        XCTAssertTrue(app.buttons["Subscriptions"].firstMatch.waitForSelected())

        // A tap on the ring's big segment (ChatGPT Plus, at nine o'clock) selects it.
        sleep(1)
        point(app, x: 80, chartY: 186).tap()
        let rail = app.descendants(matching: .any)["home-rail"]
        XCTAssertTrue((rail.value as? String)?.hasPrefix("ChatGPT Plus") == true, rail.value as? String ?? "")
        sleep(1)
        XCTAssertTrue((rail.value as? String)?.hasPrefix("ChatGPT Plus") == true)

        // A scrub on its rail, lifted, clears that tap as well.
        point(app, x: 384, chartY: 160).press(
            forDuration: 0.1,
            thenDragTo: point(app, x: 384, chartY: 300),
            withVelocity: .slow,
            thenHoldForDuration: 0.5
        )
        XCTAssertTrue(rail.waitForValue("14 subscriptions, none selected"))
        point(app, x: 80, chartY: 186).tap()
        XCTAssertTrue((rail.value as? String)?.hasPrefix("ChatGPT Plus") == true)

        // The ring's empty centre counts as outside.
        point(app, x: 201, chartY: 186).tap()
        XCTAssertEqual(rail.value as? String, "14 subscriptions, none selected")

        // A swipe right goes back; switching chart clears any selection.
        point(app, x: 80, chartY: 186).tap()
        readout.swipeRight()
        XCTAssertTrue(app.buttons["Months"].firstMatch.waitForSelected())
        expectReadout(app, startsWith: "Per month")

        // On Category, a swipe across the cube pages too.
        readout.swipeRight()
        XCTAssertTrue(app.buttons["Category"].firstMatch.waitForSelected())
        sleep(1)
        point(app, x: 260, chartY: 120).press(
            forDuration: 0.05,
            thenDragTo: point(app, x: 60, chartY: 130),
            withVelocity: .fast,
            thenHoldForDuration: 0
        )
        XCTAssertTrue(app.buttons["Months"].firstMatch.waitForSelected())
    }
}

/// The native tab bar: the + opens the editor without leaving the tab, the ⚠ pill
/// opens All, and scrolling All down minimises the bar.
@MainActor
final class TabBarUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    func testTabBarAddAndAttention() {
        let app = TestDay.launch()
        let home = app.tabBars.buttons["Home"].firstMatch
        XCTAssertTrue(home.waitForExistence(timeout: 10))
        XCTAssertTrue(home.isSelected)

        let add = app.buttons["Add subscription"].firstMatch
        XCTAssertTrue(add.exists)

        // The + opens the editor and the bar stays on Home.
        add.tap()
        XCTAssertTrue(app.navigationBars["New Subscription"].waitForExistence(timeout: 3))
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(home.waitForSelected())
        XCTAssertFalse(app.navigationBars["New Subscription"].exists)

        // The ⚠ pill opens All.
        app.buttons.matching(NSPredicate(format: "label ENDSWITH %@", "attention")).firstMatch.tap()
        let all = app.tabBars.buttons["All"].firstMatch
        XCTAssertTrue(all.waitForSelected())

        // Scrolling the list down minimises the bar; scrolling up brings it back.
        // Minimised, the bar keeps only the selected tab and the + circle.
        let calendar = app.tabBars.buttons["Calendar"].firstMatch
        XCTAssertTrue(calendar.exists)
        app.swipeUp(velocity: .slow)
        let hidden = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: calendar)
        XCTAssertEqual(XCTWaiter().wait(for: [hidden], timeout: 3), .completed)
        app.swipeDown(velocity: .slow)
        XCTAssertTrue(calendar.waitForExistence(timeout: 3))
    }
}

private extension XCUIElement {
    func waitForValue(_ text: String, timeout: TimeInterval = 2) -> Bool {
        let matches = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", text), object: self)
        return XCTWaiter().wait(for: [matches], timeout: timeout) == .completed
    }

    /// Waits a moment for the element to be selected, as a paging animation settles.
    func waitForSelected(timeout: TimeInterval = 2) -> Bool {
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isSelected == true"), object: self)
        return XCTWaiter().wait(for: [selected], timeout: timeout) == .completed
    }
}
