import XCTest

/// Home's ⚠ pill, and Edit on what is missing. Fixtures only, and no network.
@MainActor
final class AttentionUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(_ arguments: [String] = []) -> XCUIApplication {
        let app = TestDay.launch(["-fixture", "mixed"] + arguments)
        XCTAssertTrue(app.descendants(matching: .any)["home-readout"].waitForExistence(timeout: 10))
        return app
    }

    private func value(_ app: XCUIApplication, _ row: String) -> String { app.buttons["form-\(row)"].value as? String ?? "" }

    private func expectForm(_ app: XCUIApplication, _ name: String) {
        XCTAssertTrue(app.textFields["form-name"].waitForExistence(timeout: 4))
        XCTAssertEqual(app.staticTexts["form-title"].label, "Edit")
        XCTAssertEqual(app.textFields["form-name"].value as? String, name)
        // Nothing is focused, and no wheels are open.
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        XCTAssertEqual(app.pickerWheels.count, 0)
    }

    func testTwoAndThenOne() {
        let app = launch()
        let pill = app.buttons["home-attention"]
        XCTAssertTrue(pill.waitForLabel("2 subscriptions need attention"))
        let frame = pill.frame
        pill.tap()
        XCTAssertTrue(app.descendants(matching: .any)["attention-panel"].waitForExistence(timeout: 3))
        let panel = app.descendants(matching: .any)["attention-panel"].firstMatch
        XCTAssertEqual(panel.frame.maxX, frame.maxX, accuracy: 1)
        XCTAssertGreaterThan(panel.frame.minY, frame.maxY)
        XCTAssertEqual(app.buttons["attention-No date"].label, "No date, No payment date")
        XCTAssertEqual(app.buttons["attention-No rate at all"].label, "No rate at all, No CHF rate")
        XCTAssertLessThan(app.buttons["attention-No date"].frame.minY, app.buttons["attention-No rate at all"].frame.minY)
        XCTAssertFalse(app.buttons["home-month"].isHittable)

        app.buttons["attention-No rate at all"].tap()
        expectForm(app, "No rate at all")
        let rate = app.textFields["form-rate"]
        XCTAssertTrue(rate.isHittable)
        let price = app.staticTexts["form-price-line"]
        XCTAssertEqual(price.label, "No CHF exchange rate")
        rate.tap()
        rate.typeText(testNumber(1.1, fractionDigits: 1, in: app))
        let converted = testNumber(10.99, fractionDigits: 2, in: app)
        XCTAssertTrue(price.waitUntil(NSPredicate(format: "label BEGINSWITH %@", converted)), price.label)
        app.buttons["form-save"].tap()
        // Back on Home, with one left.
        XCTAssertTrue(pill.waitForExistence(timeout: 4))
        let one = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == '1 subscription needs attention'"), object: pill)
        XCTAssertEqual(XCTWaiter().wait(for: [one], timeout: 4), .completed, pill.label)

        // It opens at once.
        pill.tap()
        expectForm(app, "No date")
        XCTAssertFalse(app.textFields["form-rate"].exists)
        let first = app.buttons["form-First payment"]
        XCTAssertTrue(first.waitForHittable())
        XCTAssertEqual(value(app, "First payment"), "No date")
        first.tap()
        XCTAssertTrue(app.buttons["day-done"].waitForHittable())
        XCTAssertTrue(first.waitUntil(NSPredicate(format: "value ENDSWITH %@", "\(TestDay.year)")))
        // Cleared, it is missing again.
        app.buttons["day-none"].tap()
        XCTAssertTrue(app.buttons["day-done"].waitForNonExistence(timeout: 3))
        XCTAssertTrue(first.waitForValue("No date"))
        first.tap()
        XCTAssertTrue(app.buttons["day-done"].waitForHittable())
        app.buttons["day-done"].tap()
        app.buttons["form-save"].tap()
        XCTAssertTrue(pill.waitForNonExistence(timeout: 5))
    }

    /// A rate that comes from the network takes its subscription out of the list.
    func testARateThatArrives() {
        let app = launch(["-rateStub", "1.1"])
        XCTAssertTrue(app.buttons["home-attention"].waitForLabel("1 subscription needs attention"))
        app.buttons["home-attention"].tap()
        expectForm(app, "No date")
    }
}
