import XCTest

/// The detail sheet: opening, closing, its payments, and editing from it. Fixtures only.
@MainActor
final class DetailUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(_ fixture: String = "mixed", _ arguments: [String] = []) -> XCUIApplication {
        let app = TestDay.launch(["-tab", "all", "-fixture", fixture, "-allSorting", "name"] + arguments)
        XCTAssertTrue(app.scrollViews["subscriptions-list"].waitForExistence(timeout: 10))
        return app
    }

    /// The list of cancelled ones, or All.
    private func show(_ app: XCUIApplication, cancelled: Bool) {
        let back = app.buttons["all-back"]
        if cancelled, !back.exists {
            app.buttons["all-sort"].tap()
            XCTAssertTrue(app.buttons["panel-Cancelled"].waitForExistence(timeout: 2))
            app.buttons["panel-Cancelled"].tap()
            XCTAssertTrue(back.waitForExistence(timeout: 3))
        } else if !cancelled, back.exists {
            back.tap()
            XCTAssertTrue(back.waitForNonExistence(timeout: 3))
        }
    }

    private func expectClosed(_ app: XCUIApplication) {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.staticTexts["detail-name"])
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 4), .completed)
    }

    func testOpensAndCloses() {
        let app = launch()
        app.openSubscription("Dollar plan")
        let readout = app.descendants(matching: .any)["detail-readout"]
        XCTAssertTrue(readout.label.hasPrefix("AI tools, \(testNumber(121.71, fractionDigits: 2, in: app))"), readout.label)
        XCTAssertTrue(readout.label.hasSuffix("/ yr"), readout.label)
        // The facts, and the next payment as one element.
        XCTAssertTrue((app.descendants(matching: .any)["A year"].firstMatch.value as? String)?.contains("€") == true)
        XCTAssertTrue(app.descendants(matching: .any)["Total spent"].exists && app.descendants(matching: .any)["Since"].exists)
        let next = app.descendants(matching: .any)["detail-next"].firstMatch
        XCTAssertTrue(next.label.hasPrefix("Next payment, "), next.label)
        // Once, on the right.
        XCTAssertEqual(next.frame.maxX, app.frame.width - 20, accuracy: 2)
        app.buttons["detail-close"].tap()
        expectClosed(app)
        // Swiped down.
        app.openSubscription("Dollar plan")
        app.dismissSheet(from: app.staticTexts["detail-name"])
        expectClosed(app)
    }

    func testEveryKindOpens() {
        let app = launch()
        for name in ["Access left", "Cancelled", "Domain", "Estimate", "Large yearly", "No date", "No rate at all", "Old monthly", "Quarterly", "Trial", "Weekly box"] {
            let inactive = ["Access left", "Cancelled"].contains(name)
            show(app, cancelled: inactive)
            app.openSubscription(name)
            XCTAssertEqual(app.descendants(matching: .any)["detail-history"].exists, name != "No date")
            XCTAssertEqual(app.buttons["Account page"].exists, name == "Old monthly")
            // The card always ends with the reminder, "Off" when none comes.
            XCTAssertTrue(app.descendants(matching: .any)["detail-reminder"].exists, name)
            XCTAssertEqual(app.descendants(matching: .any)["detail-next"].exists, !["Cancelled", "No date"].contains(name), name)
            let isMonthly = !["Cancelled", "Domain", "Large yearly", "Quarterly", "Weekly box"].contains(name)
            XCTAssertTrue(app.descendants(matching: .any)[isMonthly ? "A year" : "A month"].exists, name)
            app.buttons["detail-close"].tap()
            expectClosed(app)
        }
    }

    func testEarlierReflowsMixedCurrenciesAtStandardTextSize() {
        let app = TestDay.launch(["-tab", "all", "-fixture", "detail", "-detail", "Mixed history"])
        let earlier = app.descendants(matching: .any)["detail-row-earlier"].firstMatch
        XCTAssertTrue(earlier.waitForExistence(timeout: 10))
        XCTAssertTrue(earlier.label.contains("Earlier"), earlier.label)
        XCTAssertEqual(earlier.label.filter { $0 == "+" }.count, 3, earlier.label)
        XCTAssertGreaterThan(earlier.frame.height, 42)
    }

    func testAccessibilityTextReflowsFactsAndCard() {
        let app = TestDay.launch([
            "-tab", "all", "-fixture", "calendar", "-detail", "Raised",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
        ])

        let detail = app.scrollViews["detail-scroll"]
        let facts = app.descendants(matching: .any)["detail-facts"].firstMatch
        XCTAssertTrue(facts.waitForExistence(timeout: 10))
        let annual = facts.descendants(matching: .any)["A year"].firstMatch
        let spent = facts.descendants(matching: .any)["Total spent"].firstMatch
        let since = facts.descendants(matching: .any)["Since"].firstMatch
        XCTAssertTrue(annual.exists && spent.exists && since.exists)
        XCTAssertGreaterThan(spent.frame.minY, annual.frame.minY)
        XCTAssertGreaterThan(since.frame.minY, spent.frame.minY)
        XCTAssertEqual(spent.frame.width, facts.frame.width, accuracy: 1)

        let reminder = app.descendants(matching: .any)["detail-reminder"].firstMatch
        for _ in 0..<6 where !reminder.isHittable || reminder.frame.maxY > detail.frame.maxY {
            detail.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(reminder.isHittable)
        XCTAssertGreaterThan(reminder.frame.height, 100)
        XCTAssertTrue(reminder.label.contains("Reminder"), reminder.label)

        app.buttons["detail-edit"].tap()
        let editor = app.scrollViews["form-scroll"]
        XCTAssertTrue(editor.waitForExistence(timeout: 3))
        let date = app.buttons["form-change-date-0"]
        let amount = app.textFields["form-change-0"]
        let remove = app.buttons["form-remove-change-0"]
        for _ in 0..<8 where !amount.isHittable || amount.frame.maxY > editor.frame.maxY {
            editor.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(date.isHittable && amount.isHittable && remove.isHittable)
        XCTAssertGreaterThan(amount.frame.midY, date.frame.maxY)
        XCTAssertGreaterThan(amount.frame.width, editor.frame.width / 2)
        XCTAssertEqual(amount.frame.midY, remove.frame.midY, accuracy: 2)

        date.tap()
        XCTAssertTrue(app.pickerWheels.firstMatch.waitForExistence(timeout: 3))
    }

    func testLongNameScrollsAtAccessibilityTextSize() {
        let name = "A subscription with a name far too long for its card"
        let app = TestDay.launch([
            "-tab", "all", "-fixture", "mixed", "-detail", name,
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
        ])
        let detail = app.scrollViews["detail-scroll"]
        let title = detail.staticTexts["detail-name"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertEqual(title.label, name)
        let titleTop = title.frame.minY
        let close = app.buttons["detail-close"]
        let closeTop = close.frame.minY

        detail.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65)).press(
            forDuration: 0.05, thenDragTo: detail.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)),
            withVelocity: .slow, thenHoldForDuration: 0.2
        )
        XCTAssertLessThan(title.frame.minY, titleTop)
        XCTAssertTrue(close.isHittable && app.buttons["detail-more"].isHittable && app.buttons["detail-edit"].isHittable)
        XCTAssertEqual(close.frame.minY, closeTop, accuracy: 1)
    }

    func testAPaymentLightsAndGoesOut() {
        let app = launch()
        app.openSubscription("Large yearly")
        let history = app.descendants(matching: .any)["detail-history"]
        XCTAssertTrue(history.waitForHittable())
        // The strip's blocks run down from the left: the one at the left end is paid.
        let scan = stride(from: 0.2, to: 0.8, by: 0.03).map { CGVector(dx: $0, dy: 0.35) }
        var hit: XCUICoordinate?
        for offset in scan {
            let point = history.coordinate(withNormalizedOffset: offset)
            point.tap()
            if app.staticTexts["detail-payment"].waitForExistence(timeout: 0.6) { hit = point; break }
        }
        guard let hit else { return XCTFail("No payment lit") }
        XCTAssertTrue(app.staticTexts["detail-payment"].label.hasSuffix("paid"), app.staticTexts["detail-payment"].label)
        // It takes the whole row, and gives it back.
        XCTAssertFalse(app.descendants(matching: .any)["detail-next"].exists)
        XCTAssertEqual(history.value as? String, app.staticTexts["detail-payment"].label)
        // The same one again, then elsewhere.
        hit.tap()
        XCTAssertFalse(app.staticTexts["detail-payment"].waitForExistence(timeout: 0.6))
        hit.tap()
        XCTAssertTrue(app.staticTexts["detail-payment"].waitForExistence(timeout: 1))
        app.descendants(matching: .any)["detail-readout"].tap()
        XCTAssertFalse(app.staticTexts["detail-payment"].waitForExistence(timeout: 0.6))
        XCTAssertTrue(app.descendants(matching: .any)["detail-next"].exists)
    }

    func testEditingReturnsToDetailWithTheNewValues() {
        let app = launch()
        app.openSubscription("Dollar plan")
        app.buttons["detail-edit"].tap()
        XCTAssertTrue(app.staticTexts["form-title"].waitForExistence(timeout: 3))
        XCTAssertEqual(app.staticTexts["form-title"].label, "Edit")
        let name = app.textFields["form-name"]
        name.tap()
        name.typeText(" 2")
        app.buttons["form-save"].tap()
        let renamed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == 'Dollar plan 2'"), object: app.staticTexts["detail-name"])
        XCTAssertEqual(XCTWaiter().wait(for: [renamed], timeout: 5), .completed)
        app.buttons["detail-close"].tap()
        expectClosed(app)
        XCTAssertTrue(app.buttons["Dollar plan 2"].exists)
    }

    // MARK: ···

    private func more(_ app: XCUIApplication, _ row: String) {
        app.buttons["detail-more"].tap()
        let action = app.buttons["panel-\(row)"]
        XCTAssertTrue(action.waitForExistence(timeout: 8), row)
        action.tap()
        XCTAssertTrue(action.waitForNonExistence(timeout: 3))
    }

    func testReminderOpensFromHomeOnReturn() {
        let app = TestDay.launch(["-fixture", "mixed", "-reminderOnReturn", "Domain"])
        let home = app.descendants(matching: .any)["home-readout"]
        XCTAssertTrue(home.waitForExistence(timeout: 10))
        XCUIDevice.shared.press(.home)
        app.activate()

        XCTAssertTrue(app.staticTexts["detail-name"].waitForLabel("Domain", timeout: 8))
        app.buttons["detail-close"].tap()
        expectClosed(app)
        XCTAssertTrue(home.waitForExistence(timeout: 4))
    }

    func testReminderWaitsForAnEditedDraft() throws {
        let app = launch("mixed", ["-reminderOnReturn", "Domain"])
        app.openSubscription("Dollar plan")
        more(app, "Duplicate")
        let name = app.textFields["form-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText(" draft")
        XCTAssertTrue(name.waitUntil(NSPredicate(format: "value CONTAINS ' draft'"), timeout: 8))
        let typed = try XCTUnwrap(name.value as? String)

        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(name.waitForValue(typed, timeout: 8))
        // iOS can dismiss the keyboard or restore it with no valid tap point on the focused field.
        if !app.keyboards.firstMatch.waitForExistence(timeout: 3) { name.tap() }
        name.typeText("!")
        XCTAssertTrue(name.waitUntil(NSPredicate(format: "value CONTAINS '!'"), timeout: 8))
        app.buttons["form-close"].tap()
        let discard = app.alerts["Discard changes?"].buttons["Discard"]
        XCTAssertTrue(discard.waitForHittable())
        discard.tap()

        // The editor and the underlying subscription close before the reminder opens.
        XCTAssertTrue(name.waitForNonExistence(timeout: 8))
        let reminded = app.staticTexts.matching(NSPredicate(format: "identifier == 'detail-name' AND label == 'Domain'"))
        XCTAssertTrue(reminded.firstMatch.waitForExistence(timeout: 8))
        app.buttons["detail-close"].tap()
        expectClosed(app)
    }

    func testDuplicate() {
        let app = launch()
        app.openSubscription("Dollar plan")
        more(app, "Duplicate")
        XCTAssertTrue(app.textFields["form-name"].waitForExistence(timeout: 3))
        XCTAssertEqual(app.textFields["form-name"].value as? String, "Dollar plan copy")
        // Nothing is written until it is added.
        app.buttons["form-close"].tap()
        XCTAssertTrue(app.textFields["form-name"].waitForNonExistence(timeout: 3))
        more(app, "Duplicate")
        XCTAssertTrue(app.buttons["form-save"].waitForHittable())
        app.buttons["form-save"].tap()
        XCTAssertTrue(app.textFields["form-name"].waitForNonExistence(timeout: 3))
        XCTAssertEqual(app.staticTexts["detail-name"].label, "Dollar plan")
        app.buttons["detail-close"].tap()
        expectClosed(app)
        XCTAssertTrue(app.buttons["Dollar plan copy"].waitForExistence(timeout: 2))
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Dollar plan'")).count, 2)
    }

    func testCancelAndReactivate() {
        let app = launch()
        app.openSubscription("Dollar plan")
        more(app, "Mark as cancelled…")
        XCTAssertTrue(app.buttons["cancel-confirm"].waitForExistence(timeout: 2))
        app.buttons["Keep"].tap()
        XCTAssertTrue(app.buttons["cancel-confirm"].waitForNonExistence(timeout: 3))
        let readout = app.descendants(matching: .any)["detail-readout"]
        XCTAssertFalse(readout.label.contains("Cancelled"))
        more(app, "Mark as cancelled…")
        // The wheels are always open here.
        XCTAssertEqual(app.pickerWheels.count, 3)
        app.pickerWheels.matching(NSPredicate(format: "value BEGINSWITH %@", "\(TestDay.year)")).firstMatch
            .adjust(toPickerWheelValue: "\(TestDay.year + 1)")
        app.buttons["cancel-confirm"].tap()
        let cancelled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS 'Cancelled · ends'"), object: readout)
        XCTAssertEqual(XCTWaiter().wait(for: [cancelled], timeout: 4), .completed, readout.label)
        app.buttons["detail-close"].tap()
        expectClosed(app)
        XCTAssertFalse(app.buttons["Dollar plan"].exists)
        show(app, cancelled: true)
        app.openSubscription("Dollar plan")
        more(app, "Reactivate")
        XCTAssertTrue(app.buttons["form-save"].waitForExistence(timeout: 3))
        app.buttons["form-save"].tap()
        let back = XCTNSPredicateExpectation(predicate: NSPredicate(format: "NOT (label CONTAINS 'Cancelled')"), object: readout)
        XCTAssertEqual(XCTWaiter().wait(for: [back], timeout: 4), .completed)
    }

    /// The action buttons are hidden from VoiceOver in favour of custom actions
    /// on the card. Touch the revealed button at its position in the list.
    private func swipeAction(_ app: XCUIApplication, card name: String, delete: Bool = false) {
        let frame = app.revealSubscription(name).frame
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let start = origin.withOffset(CGVector(dx: frame.maxX - 35, dy: frame.midY))
        let action = origin.withOffset(CGVector(dx: frame.maxX - (delete ? 35 : 111), dy: frame.midY))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: -145, dy: 0)),
                    withVelocity: .slow, thenHoldForDuration: 0.1)
        action.tap()
    }

    func testSwipeKeepLeavesSubscriptionActive() {
        let app = launch()
        swipeAction(app, card: "Dollar plan")
        let confirm = app.buttons["cancel-confirm"]
        XCTAssertTrue(confirm.waitForHittable())
        app.buttons["Keep"].tap()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 3))
        swipeAction(app, card: "Dollar plan", delete: true)
        let alert = app.alerts["Delete Dollar plan?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 3))
        alert.buttons["Keep"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 3))
        app.openSubscription("Dollar plan")
    }

    func testSwipeReactivationWaitsForConfirmation() {
        let app = launch()
        show(app, cancelled: true)
        swipeAction(app, card: "Access over")
        let save = app.buttons["form-save"]
        XCTAssertTrue(save.waitForHittable())
        save.tap()
        let alert = app.alerts["Include past payments?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 3))
        alert.buttons["Keep editing"].tap()
        app.buttons["form-close"].tap()
        XCTAssertTrue(save.waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.buttons["all-back"].exists)
        app.openSubscription("Access over")
        XCTAssertTrue(app.descendants(matching: .any)["detail-readout"].label.contains("Cancelled"))
    }

    func testDelete() {
        let app = launch()
        app.openSubscription("Dollar plan")
        more(app, "Delete…")
        let alert = app.alerts["Delete Dollar plan?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 2))
        XCTAssertTrue(alert.staticTexts.matching(NSPredicate(format: "label CONTAINS 'can’t be undone'")).firstMatch.exists)
        alert.buttons["Keep"].tap()
        XCTAssertFalse(alert.buttons["Cancel"].exists)
        XCTAssertTrue(alert.waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["detail-name"].exists)
        more(app, "Delete…")
        alert.buttons["Delete"].tap()
        // The sheet goes with it.
        expectClosed(app)
        XCTAssertFalse(app.buttons["Dollar plan"].exists)
    }

    /// Deleting and cancelling from Detail while something is picked on Home.
    func testHomesPickOutlivesChangesFromDetail() {
        let app = TestDay.launch(["-fixture", "many", "-allSorting", "name"])
        XCTAssertTrue(app.descendants(matching: .any)["home-readout"].waitForExistence(timeout: 10))
        let rail = app.descendants(matching: .any)["home-rail"]
        XCTAssertTrue(rail.waitForExistence(timeout: 3))
        let selected = NSPredicate(format: "value BEGINSWITH %@", "AI tools 2, ")
        // The last tick of all.
        let angle = 345 * Double.pi / 180
        app.chartPoint(x: 201 + 120 * sin(angle), y: 186 - 120 * cos(angle)).tap()
        XCTAssertTrue(rail.waitUntil(selected))
        app.tabBars.buttons["All"].firstMatch.tap()
        app.openSubscription("Cloud storage 1")
        more(app, "Delete…")
        app.alerts.firstMatch.buttons["Delete"].tap()
        expectClosed(app)
        app.tabBars.buttons["Home"].firstMatch.tap()
        XCTAssertTrue(rail.waitUntil(selected), rail.value as? String ?? "")
        app.tabBars.buttons["All"].firstMatch.tap()
        app.openSubscription("AI tools 2")
        more(app, "Mark as cancelled…")
        app.buttons["cancel-confirm"].tap()
        XCTAssertTrue(app.buttons["cancel-confirm"].waitForNonExistence(timeout: 3))
        app.buttons["detail-close"].tap()
        expectClosed(app)
        app.tabBars.buttons["Home"].firstMatch.tap()
        XCTAssertTrue(rail.waitForValue("17 subscriptions, none selected"))
    }
}
