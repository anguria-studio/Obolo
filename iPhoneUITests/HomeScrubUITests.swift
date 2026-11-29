import XCTest

/// Drives Home's scrubs with real touches: down the rail, along the month columns, and
/// a flick back a year. Each gesture holds at its end, so a screenshot taken from
/// outside (`xcrun simctl io booted screenshot`) can catch the held state.
///
/// Positions are in points on a 402 pt wide iPhone (17 Pro): the chart's top edge sits
/// at 232 pt, and the rail at x 384.
@MainActor
final class HomeScrubUITests: XCTestCase {
    private static let chartTop: CGFloat = 232
    private static let hold: TimeInterval = 4

    override func setUp() {
        continueAfterFailure = false
    }

    private func point(_ app: XCUIApplication, x: CGFloat, chartY: CGFloat) -> XCUICoordinate {
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: Self.chartTop + chartY))
    }

    func testScrubs() {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.staticTexts["Per month · average"].waitForExistence(timeout: 10))

        // VoiceOver reads the rail as one adjustable element.
        let rail = app.descendants(matching: .any)["home-rail"]
        XCTAssertTrue(rail.exists)
        XCTAssertEqual(rail.label, "Subscriptions")
        XCTAssertEqual(rail.value as? String, "14 subscriptions, none selected")

        // Category: from the top tick down to the middle of the rail, then hold.
        point(app, x: 384, chartY: 144).press(
            forDuration: 0.1,
            thenDragTo: point(app, x: 384, chartY: 279),
            withVelocity: .slow,
            thenHoldForDuration: Self.hold
        )
        // Released: the readout is the average again.
        XCTAssertTrue(app.staticTexts["Per month · average"].waitForExistence(timeout: 3))

        // Subs: the same rail, held on the last tick past the end (rubber band).
        app.buttons["Subscriptions"].firstMatch.tap()
        point(app, x: 384, chartY: 200).press(
            forDuration: 0.1,
            thenDragTo: point(app, x: 384, chartY: 350),
            withVelocity: .slow,
            thenHoldForDuration: Self.hold
        )

        // Months: from January along to August, then hold.
        app.buttons["Months"].firstMatch.tap()
        point(app, x: 64, chartY: 250).press(
            forDuration: 0.1,
            thenDragTo: point(app, x: 260, chartY: 250),
            withVelocity: .slow,
            thenHoldForDuration: Self.hold
        )
        XCTAssertTrue(app.staticTexts["Per month · average"].waitForExistence(timeout: 3))

        // A quick flick to the right pages back a year.
        point(app, x: 120, chartY: 250).press(
            forDuration: 0.05,
            thenDragTo: point(app, x: 330, chartY: 250),
            withVelocity: .fast,
            thenHoldForDuration: 0
        )
        sleep(UInt32(Self.hold))
    }
}
