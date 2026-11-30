import XCTest

/// New and Edit. Fixtures only.
@MainActor
final class FormUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(_ arguments: [String] = []) -> XCUIApplication {
        let app = TestDay.launch(["-tab", "all", "-fixture", "mixed", "-allSorting", "name"] + arguments)
        XCTAssertTrue(app.scrollViews["subscriptions-list"].waitForExistence(timeout: 10))
        return app
    }

    private func new(_ app: XCUIApplication) {
        app.buttons["Add subscription"].firstMatch.tap()
        XCTAssertTrue(app.textFields["form-name"].waitForExistence(timeout: 3))
        sleep(1)
    }

    private func edit(_ app: XCUIApplication, _ name: String) {
        let card = app.buttons[name].firstMatch
        for _ in 0..<6 where !card.exists || card.frame.maxY > 780 { app.swipeUp(velocity: .slow) }
        card.tap()
        XCTAssertTrue(app.buttons["detail-edit"].waitForExistence(timeout: 3))
        sleep(1)
        app.buttons["detail-edit"].tap()
        XCTAssertTrue(app.textFields["form-name"].waitForExistence(timeout: 3))
        sleep(1)
    }

    private func expectClosed(_ app: XCUIApplication) {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.staticTexts["form-title"])
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 5), .completed)
    }

    private func closePanel(_ app: XCUIApplication) {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.9)).tap()
        sleep(1)
    }

    func testNewWithTheFewestFields() {
        let app = launch()
        new(app)
        // The name is being typed, and nothing can be added yet.
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        XCTAssertFalse(app.buttons["form-save"].isEnabled)
        app.typeText("Aardvark")
        XCTAssertFalse(app.buttons["form-save"].isEnabled)
        XCTAssertEqual(app.staticTexts["form-price-line"].label, "Price is required")
        app.textFields["form-amount"].tap()
        app.textFields["form-amount"].typeText("7,5")
        XCTAssertTrue(app.buttons["form-save"].isEnabled)
        XCTAssertTrue(app.staticTexts["form-price-line"].label.hasPrefix("90,00"))
        // Written out once it is left.
        app.textFields["form-name"].tap()
        XCTAssertEqual(app.textFields["form-amount"].value as? String, "7,50")
        app.buttons["form-save"].tap()
        expectClosed(app)
        XCTAssertTrue(app.buttons["Aardvark"].waitForExistence(timeout: 3))
        XCTAssertTrue((app.buttons["Aardvark"].value as? String)?.contains("7,50") == true)
    }

    func testEditWithoutChangesClosesAndKeepsEverything() {
        let app = launch()
        let before = app.buttons["Old monthly"].firstMatch.value as? String
        edit(app, "Old monthly")
        XCTAssertEqual(app.staticTexts["form-title"].label, "Edit")
        // Nothing is focused, and its account page opens More options.
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        XCTAssertEqual(app.buttons["form-more"].value as? String, "Expanded")
        XCTAssertEqual(app.textFields["form-account"].value as? String, "https://example.com/account")
        app.buttons["form-close"].tap()
        expectClosed(app)
        app.buttons["detail-edit"].tap()
        XCTAssertTrue(app.buttons["form-save"].waitForExistence(timeout: 3))
        sleep(1)
        app.buttons["form-save"].tap()
        expectClosed(app)
        app.buttons["detail-close"].tap()
        sleep(1)
        XCTAssertEqual(app.buttons["Old monthly"].firstMatch.value as? String, before)
    }

    func testUnsavedChangesAreAskedAbout() {
        let app = launch()
        new(app)
        app.buttons["form-close"].tap()
        expectClosed(app)

        new(app)
        app.typeText("Half")
        app.buttons["form-close"].tap()
        let alert = app.alerts["Discard changes?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 2))
        alert.buttons["Keep editing"].tap()
        sleep(1)
        XCTAssertEqual(app.textFields["form-name"].value as? String, "Half")
        // Swiped down, it asks too.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.115)).press(
            forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)), withVelocity: .fast, thenHoldForDuration: 0
        )
        XCTAssertTrue(alert.waitForExistence(timeout: 3))
        alert.buttons["Discard"].tap()
        expectClosed(app)
        XCTAssertFalse(app.buttons["Half"].exists)
    }

    func testEveryPanel() {
        let app = launch()
        new(app)
        app.typeText("Panels")
        app.textFields["form-amount"].tap()
        app.textFields["form-amount"].typeText("10")

        app.buttons["form-currency"].tap()
        XCTAssertTrue(app.buttons["panel-USD"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.buttons["panel-EUR"].isSelected)
        app.buttons["panel-USD"].tap()
        sleep(1)
        XCTAssertEqual(app.buttons["form-currency"].label, "Currency, USD")

        app.buttons["form-Category"].tap()
        XCTAssertTrue(app.buttons["category-Music"].waitForExistence(timeout: 2))
        XCTAssertFalse(app.buttons["form-Category"].isHittable)
        app.buttons["category-Music"].tap()
        sleep(1)
        XCTAssertEqual(app.buttons["form-Category"].value as? String, "Music")

        app.buttons["form-Repeats"].tap()
        XCTAssertTrue(app.buttons["panel-Yearly"].waitForExistence(timeout: 2))
        app.buttons["panel-Yearly"].tap()
        sleep(1)
        XCTAssertEqual(app.buttons["form-Repeats"].value as? String, "Yearly")
        app.buttons["form-Repeats"].tap()
        app.buttons["panel-Other…"].tap()
        sleep(1)
        XCTAssertEqual(app.textFields["form-count"].value as? String, "2")
        app.buttons["Months"].tap()
        // At its far end, after the number.
        app.textFields["form-count"].coordinate(withNormalizedOffset: CGVector(dx: 0.99, dy: 0.5)).tap()
        app.textFields["form-count"].typeText("\(XCUIKeyboardKey.delete.rawValue)6")
        sleep(1)

        app.buttons["form-icon"].tap()
        XCTAssertTrue(app.buttons["Letter"].waitForExistence(timeout: 2))
        app.buttons["Letter"].tap()
        XCTAssertTrue(app.buttons["letter-violet"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.buttons["letter-blue"].isSelected)
        app.buttons["letter-violet"].tap()
        XCTAssertTrue(app.buttons["letter-violet"].isSelected)
        closePanel(app)

        app.buttons["form-save"].tap()
        expectClosed(app)
        for _ in 0..<4 where !app.buttons["Panels"].exists { app.swipeUp(velocity: .slow) }
        let value = app.buttons["Panels"].value as? String ?? ""
        XCTAssertTrue(value.hasPrefix("Music, no payment date") && value.contains("every 6 months"), value)
    }

    // MARK: Dates

    private func wheel(_ app: XCUIApplication, _ value: String) -> XCUIElement {
        app.pickerWheels.matching(NSPredicate(format: "value BEGINSWITH %@", value)).firstMatch
    }

    private func value(_ app: XCUIApplication, _ row: String) -> String { app.buttons["form-\(row)"].value as? String ?? "" }

    func testTheWheelsOpenSpinAndFold() {
        let app = launch()
        new(app)
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        XCTAssertEqual(value(app, "First payment"), "Optional")
        app.buttons["form-First payment"].tap()
        // Empty: today at once. The keyboard goes, and the pills can be reached.
        XCTAssertTrue(app.buttons["day-today"].waitForExistence(timeout: 2))
        sleep(1)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        // On one line: No date, then Today and Done together on the right.
        let none = app.buttons["day-none"], now = app.buttons["day-today"], done = app.buttons["day-done"]
        XCTAssertTrue(none.isHittable && now.isHittable && done.isHittable)
        XCTAssertEqual(done.label, "Done")
        XCTAssertEqual(none.frame.midY, done.frame.midY, accuracy: 0.5)
        XCTAssertEqual(now.frame.midY, done.frame.midY, accuracy: 0.5)
        XCTAssertGreaterThan(now.frame.minX, none.frame.maxX + 8)
        XCTAssertEqual(done.frame.minX - now.frame.maxX, 8, accuracy: 0.5)
        XCTAssertLessThan(done.frame.maxX, app.frame.width)
        XCTAssertEqual(app.pickerWheels.count, 3)
        let today = value(app, "First payment")
        XCTAssertTrue(today.hasSuffix("\(TestDay.year)"), today)

        // It is kept as a wheel settles, before any Done.
        wheel(app, "\(TestDay.year)").adjust(toPickerWheelValue: "\(TestDay.year - 2)")
        sleep(1)
        XCTAssertTrue(value(app, "First payment").hasSuffix("\(TestDay.year - 2)"), value(app, "First payment"))
        // Today brings it back, and leaves it open.
        app.buttons["day-today"].tap()
        sleep(1)
        XCTAssertEqual(value(app, "First payment"), today)
        XCTAssertTrue(app.buttons["day-today"].exists)
        wheel(app, "\(TestDay.year)").adjust(toPickerWheelValue: "\(TestDay.year - 1)")
        sleep(1)
        // The row folds it, with what was picked.
        app.buttons["form-First payment"].tap()
        XCTAssertTrue(app.buttons["day-today"].waitForNonExistence(timeout: 2))
        XCTAssertTrue(value(app, "First payment").hasSuffix("\(TestDay.year - 1)"))
        // Opened again, it keeps the day it has.
        let kept = value(app, "First payment")
        app.buttons["form-First payment"].tap()
        XCTAssertTrue(app.buttons["day-none"].waitForExistence(timeout: 2))
        sleep(1)
        XCTAssertEqual(value(app, "First payment"), kept)
        // No date clears and folds.
        app.buttons["day-none"].tap()
        XCTAssertTrue(app.buttons["day-today"].waitForNonExistence(timeout: 2))
        XCTAssertEqual(value(app, "First payment"), "Optional")
    }

    func testDoneFoldsTheWheels() {
        let app = launch()
        new(app)
        app.buttons["form-First payment"].tap()
        XCTAssertTrue(app.buttons["day-done"].waitForExistence(timeout: 2))
        sleep(1)
        wheel(app, "\(TestDay.year)").adjust(toPickerWheelValue: "\(TestDay.year - 2)")
        sleep(1)
        let picked = value(app, "First payment")
        XCTAssertTrue(picked.hasSuffix("\(TestDay.year - 2)"), picked)
        app.buttons["day-done"].tap()
        XCTAssertTrue(app.pickerWheels.firstMatch.waitForNonExistence(timeout: 2))
        XCTAssertEqual(value(app, "First payment"), picked)
        // The row still opens and folds them.
        app.buttons["form-First payment"].tap()
        XCTAssertTrue(app.buttons["day-done"].waitForExistence(timeout: 2))
        sleep(1)
        app.buttons["form-First payment"].tap()
        XCTAssertTrue(app.buttons["day-done"].waitForNonExistence(timeout: 2))
        XCTAssertEqual(value(app, "First payment"), picked)
    }

    func testAddWithoutDoneKeepsThePickedDay() {
        let app = launch()
        new(app)
        app.typeText("Aardvark")
        app.textFields["form-amount"].tap()
        app.textFields["form-amount"].typeText("7,5")
        app.buttons["form-First payment"].tap()
        XCTAssertTrue(app.buttons["day-done"].waitForExistence(timeout: 2))
        sleep(1)
        wheel(app, "\(TestDay.year)").adjust(toPickerWheelValue: "\(TestDay.year - 2)")
        sleep(1)
        let picked = value(app, "First payment")
        XCTAssertTrue(app.buttons["day-done"].exists)
        app.buttons["form-save"].tap()
        expectClosed(app)
        edit(app, "Aardvark")
        XCTAssertEqual(value(app, "First payment"), picked)
        XCTAssertTrue(picked.hasSuffix("\(TestDay.year - 2)"), picked)
    }

    func testOneDateIsOpenAtATime() {
        let app = launch()
        edit(app, "Old monthly")
        func open(_ row: XCUIElement) {
            row.tap()
            XCTAssertTrue(app.pickerWheels.firstMatch.waitForExistence(timeout: 2))
            sleep(1)
            XCTAssertEqual(app.pickerWheels.count, 3)
        }
        func expectFolded(line: UInt = #line) {
            XCTAssertTrue(app.pickerWheels.firstMatch.waitForNonExistence(timeout: 2), line: line)
            sleep(1)
        }
        // A field, then a panel.
        open(app.buttons["form-First payment"])
        app.textFields["form-website"].tap()
        expectFolded()
        open(app.buttons["form-First payment"])
        app.buttons["form-Category"].tap()
        XCTAssertTrue(app.buttons["category-Music"].waitForExistence(timeout: 2))
        closePanel(app)
        expectFolded()
        // Another date.
        app.buttons["form-add-change"].tap()
        sleep(1)
        app.typeText("20")
        open(app.buttons["form-First payment"])
        XCTAssertTrue(app.buttons["day-none"].exists)
        app.scrollViews["form-scroll"].swipeUp(velocity: .slow)
        app.buttons["form-change-date-0"].tap()
        sleep(1)
        XCTAssertEqual(app.pickerWheels.count, 3)
        XCTAssertFalse(app.buttons["day-none"].exists)
        app.buttons["form-change-date-0"].tap()
        expectFolded()
    }

    func testAnUntouchedDateStaysAsItWas() {
        let app = launch()
        edit(app, "Old monthly")
        let before = value(app, "First payment")
        app.buttons["form-First payment"].tap()
        XCTAssertTrue(app.pickerWheels.firstMatch.waitForExistence(timeout: 2))
        sleep(1)
        app.buttons["form-First payment"].tap()
        XCTAssertTrue(app.pickerWheels.firstMatch.waitForNonExistence(timeout: 2))
        XCTAssertEqual(value(app, "First payment"), before)
        // Nothing changed, so nothing is asked.
        app.buttons["form-close"].tap()
        expectClosed(app)
    }

    func testPriceChanges() {
        let app = launch()
        edit(app, "Old monthly")
        app.buttons["form-add-change"].tap()
        sleep(1)
        app.typeText("20")
        XCTAssertEqual(app.textFields["form-starting"].value as? String, "14,99")
        // One cycle after the first payment, years ago: it is today's price.
        app.textFields["form-name"].tap()
        sleep(1)
        XCTAssertEqual(app.textFields["form-change-0"].value as? String, "20,00")
        XCTAssertEqual(app.textFields["form-amount"].value as? String, "20,00")
        // The large amount edits that one.
        app.textFields["form-amount"].tap()
        app.textFields["form-amount"].typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 5) + "21")
        app.textFields["form-name"].tap()
        sleep(1)
        XCTAssertEqual(app.textFields["form-change-0"].value as? String, "21,00")
        XCTAssertEqual(app.textFields["form-starting"].value as? String, "14,99")
        app.buttons["form-save"].tap()
        expectClosed(app)
        XCTAssertTrue(app.descendants(matching: .any)["detail-price-1"].waitForExistence(timeout: 3))

        app.buttons["detail-edit"].tap()
        XCTAssertTrue(app.buttons["form-remove-change-0"].waitForExistence(timeout: 3))
        sleep(1)
        app.buttons["form-change-date-0"].tap()
        XCTAssertTrue(app.buttons["day-today"].waitForExistence(timeout: 2))
        XCTAssertFalse(app.buttons["day-none"].exists)
        app.buttons["day-today"].tap()
        sleep(1)
        let moved = app.buttons["form-change-date-0"].label
        XCTAssertTrue(moved.contains("\(TestDay.year)"), moved)
        // Done folds them and keeps the day; opened again, they are still there to fold.
        app.buttons["day-done"].tap()
        XCTAssertTrue(app.pickerWheels.firstMatch.waitForNonExistence(timeout: 2))
        XCTAssertEqual(app.buttons["form-change-date-0"].label, moved)
        app.buttons["form-change-date-0"].tap()
        XCTAssertTrue(app.pickerWheels.firstMatch.waitForExistence(timeout: 2))
        sleep(1)
        // Removed while its wheels are open: they go with it.
        app.buttons["form-remove-change-0"].tap()
        sleep(1)
        XCTAssertEqual(app.textFields["form-amount"].value as? String, "14,99")
        app.buttons["form-save"].tap()
        expectClosed(app)
        XCTAssertFalse(app.descendants(matching: .any)["detail-price-1"].exists)
    }

    func testMoreOptions() {
        let app = launch()
        new(app)
        app.typeText("Options")
        app.textFields["form-amount"].tap()
        app.textFields["form-amount"].typeText("3")
        XCTAssertEqual(app.buttons["form-more"].value as? String, "Collapsed")
        app.scrollViews["form-scroll"].swipeUp()
        app.buttons["form-more"].tap()
        sleep(1)
        app.scrollViews["form-scroll"].swipeUp()
        app.scrollViews["form-scroll"].buttons["Trial"].tap()
        XCTAssertTrue(app.buttons["form-Trial ends"].waitForExistence(timeout: 2))
        XCTAssertNotEqual(value(app, "Trial ends"), "Optional")
        let trialEnds = value(app, "Trial ends")
        app.buttons["form-Trial ends"].tap()
        XCTAssertTrue(app.buttons["day-done"].waitForExistence(timeout: 2))
        sleep(1)
        app.buttons["day-done"].tap()
        XCTAssertTrue(app.pickerWheels.firstMatch.waitForNonExistence(timeout: 2))
        XCTAssertEqual(value(app, "Trial ends"), trialEnds)
        app.buttons["form-Trial ends"].tap()
        XCTAssertTrue(app.buttons["day-none"].waitForExistence(timeout: 2))
        sleep(1)
        app.buttons["day-none"].tap()
        XCTAssertTrue(app.pickerWheels.firstMatch.waitForNonExistence(timeout: 2))
        XCTAssertEqual(value(app, "Trial ends"), "Optional")
        app.buttons["1 week"].tap()
        XCTAssertTrue(app.buttons["1 week"].isSelected)
        app.scrollViews["form-scroll"].swipeUp()
        app.switches["form-estimate"].firstMatch.tap()
        app.buttons["form-save"].tap()
        expectClosed(app)
        for _ in 0..<4 where !app.buttons["Options"].exists { app.swipeUp(velocity: .slow) }
        let value = app.buttons["Options"].value as? String ?? ""
        XCTAssertTrue(value.contains("about 3,00"), value)
    }

    // MARK: Logos, from a stub

    func testALogoIsFoundAndKept() {
        let app = launch(["-logoStub", "found"])
        new(app)
        app.typeText("Aardvark")
        app.textFields["form-amount"].tap()
        app.textFields["form-amount"].typeText("3")
        app.buttons["form-icon"].tap()
        XCTAssertTrue(app.staticTexts["icon-note"].waitForExistence(timeout: 2))
        XCTAssertEqual(app.staticTexts["icon-note"].label, "Add a website to fetch its logo")
        XCTAssertFalse(app.buttons["icon-fetch"].exists)
        closePanel(app)
        app.textFields["form-website"].tap()
        app.textFields["form-website"].typeText("aardvark.example\n")
        sleep(2)
        app.buttons["form-icon"].tap()
        XCTAssertTrue(app.buttons["icon-fetch"].waitForExistence(timeout: 2))
        XCTAssertEqual(app.buttons["icon-fetch"].label, "Fetch again")
        closePanel(app)
        app.buttons["form-save"].tap()
        expectClosed(app)
        // Kept: the form opens on it again, without asking.
        edit(app, "Aardvark")
        app.buttons["form-icon"].tap()
        XCTAssertTrue(app.buttons["icon-fetch"].waitForExistence(timeout: 2))
        XCTAssertEqual(app.buttons["icon-fetch"].label, "Fetch")
        closePanel(app)
        app.buttons["form-close"].tap()
        expectClosed(app)
    }

    func testALogoIsNotFound() {
        let app = launch(["-logoStub", "missing"])
        new(app)
        app.typeText("Aardvark")
        app.textFields["form-amount"].tap()
        app.textFields["form-amount"].typeText("3")
        app.textFields["form-website"].tap()
        app.textFields["form-website"].typeText("aardvark.example\n")
        sleep(2)
        app.buttons["form-icon"].tap()
        XCTAssertTrue(app.staticTexts["icon-note"].waitForExistence(timeout: 2))
        XCTAssertEqual(app.staticTexts["icon-note"].label, "Nothing found on this site")
        XCTAssertEqual(app.buttons["icon-fetch"].label, "Try again")
        app.buttons["icon-fetch"].tap()
        sleep(1)
        XCTAssertEqual(app.buttons["icon-fetch"].label, "Try again")
        closePanel(app)
        app.buttons["form-save"].tap()
        expectClosed(app)
        XCTAssertTrue(app.buttons["Aardvark"].waitForExistence(timeout: 3))
    }
}
