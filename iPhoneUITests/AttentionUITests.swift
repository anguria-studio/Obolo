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
        sleep(2)
        return app
    }

    private func value(_ app: XCUIApplication, _ row: String) -> String { app.buttons["form-\(row)"].value as? String ?? "" }

    private func expectForm(_ app: XCUIApplication, _ name: String) {
        XCTAssertTrue(app.textFields["form-name"].waitForExistence(timeout: 4))
        XCTAssertEqual(app.staticTexts["form-title"].label, "Edit")
        XCTAssertEqual(app.textFields["form-name"].value as? String, name)
        sleep(1)
        // Nothing is focused, and no wheels are open.
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        XCTAssertEqual(app.pickerWheels.count, 0)
    }

    func testTwoAndThenOne() {
        let app = launch()
        let pill = app.buttons["home-attention"]
        XCTAssertEqual(pill.label, "2 subscriptions need attention")
        let frame = pill.frame
        pill.tap()
        XCTAssertTrue(app.descendants(matching: .any)["attention-panel"].waitForExistence(timeout: 3))
        sleep(1)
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
        XCTAssertEqual(app.staticTexts["form-price-line"].label, "No CHF exchange rate")
        rate.tap()
        rate.typeText("1,1")
        XCTAssertTrue(app.staticTexts["form-price-line"].label.hasPrefix("10,99"), app.staticTexts["form-price-line"].label)
        app.buttons["form-save"].tap()
        // Back on Home, with one left.
        XCTAssertTrue(pill.waitForExistence(timeout: 4))
        let one = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == '1 subscription needs attention'"), object: pill)
        XCTAssertEqual(XCTWaiter().wait(for: [one], timeout: 4), .completed, pill.label)
        sleep(1)

        // It opens at once.
        pill.tap()
        expectForm(app, "No date")
        XCTAssertFalse(app.textFields["form-rate"].exists)
        XCTAssertEqual(value(app, "First payment"), "No date")
        app.buttons["form-First payment"].tap()
        XCTAssertTrue(app.buttons["day-done"].waitForExistence(timeout: 2))
        sleep(1)
        XCTAssertTrue(value(app, "First payment").hasSuffix("\(TestDay.year)"))
        // Cleared, it is missing again.
        app.buttons["day-none"].tap()
        sleep(1)
        XCTAssertEqual(value(app, "First payment"), "No date")
        app.buttons["form-First payment"].tap()
        XCTAssertTrue(app.buttons["day-done"].waitForExistence(timeout: 2))
        sleep(1)
        app.buttons["day-done"].tap()
        app.buttons["form-save"].tap()
        XCTAssertTrue(pill.waitForNonExistence(timeout: 5))
    }

    /// A rate that comes from the network takes its subscription out of the list.
    func testARateThatArrives() {
        let app = launch(["-rateStub", "1.1"])
        XCTAssertEqual(app.buttons["home-attention"].label, "1 subscription needs attention")
        app.buttons["home-attention"].tap()
        expectForm(app, "No date")
    }
}
