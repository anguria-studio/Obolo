import XCTest

@MainActor
func testNumber(_ value: Decimal, fractionDigits: Int, in app: XCUIApplication) -> String {
    let arguments = app.launchArguments
    let locale: Locale
    if let option = arguments.lastIndex(of: "-AppleLocale"), option + 1 < arguments.count {
        locale = Locale(identifier: arguments[option + 1])
    } else {
        locale = .current
    }
    return value.formatted(.number.locale(locale).grouping(.never).precision(.fractionLength(fractionDigits)))
}

extension XCUIApplication {
    /// Converts the design-space point to a touch inside the fitted chart: 402 × 354,
    /// or 402 × 380 on Months.
    @MainActor
    func chartPoint(x: CGFloat, y: CGFloat) -> XCUICoordinate {
        let chart = descendants(matching: .any)["home-chart"].firstMatch
        let frame = chart.frame
        let onMonths = buttons["Months"].firstMatch.isSelected
        if onMonths {
            XCTAssertTrue(descendants(matching: .any)["home-months"].firstMatch.waitForExistence(timeout: 5))
        }
        let height: CGFloat = onMonths ? 380 : 354
        let scale = min(frame.width / 402, frame.height / height)
        return chart.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .withOffset(CGVector(dx: (x - 201) * scale, dy: (y - height / 2) * scale))
    }

    @MainActor
    func revealSubscription(_ name: String, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let list = scrollViews["subscriptions-list"]
        let card = list.buttons[name].firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 5), file: file, line: line)
        // Wait for the transition before deciding to scroll past a visible card.
        for attempt in 0...6 {
            let bar = tabBars.firstMatch
            let bottom = bar.exists ? bar.frame.minY : frame.maxY
            if card.exists, card.frame.maxY <= bottom, card.waitForHittable(timeout: 8) { return card }
            if attempt < 6 { list.swipeUp(velocity: .slow) }
        }
        XCTFail("Could not reach the subscription card for \(name)", file: file, line: line)
        return card
    }

    @MainActor
    func openSubscription(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
        revealSubscription(name, file: file, line: line).tap()
        let title = staticTexts["detail-name"]
        XCTAssertTrue(title.wait(for: \.label, toEqual: name, timeout: 8), name, file: file, line: line)
    }

    @MainActor
    func dismissSheet(from title: XCUIElement) {
        title.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).press(
            forDuration: 0.05, thenDragTo: coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)),
            withVelocity: .fast, thenHoldForDuration: 0
        )
    }
}

extension XCUIElement {
    @MainActor
    func waitUntil(_ predicate: NSPredicate, timeout: TimeInterval = 3) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: self)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    @MainActor
    func waitForHittable(timeout: TimeInterval = 3) -> Bool {
        wait(for: \.isHittable, toEqual: true, timeout: timeout)
    }

    @MainActor
    func waitForValue(_ text: String, timeout: TimeInterval = 3) -> Bool {
        waitUntil(NSPredicate(format: "value == %@", text), timeout: timeout)
    }

    @MainActor
    func waitForLabel(_ text: String, timeout: TimeInterval = 3) -> Bool {
        waitUntil(NSPredicate(format: "label == %@", text), timeout: timeout)
    }

    @MainActor
    func waitForSelected(timeout: TimeInterval = 3) -> Bool {
        waitUntil(NSPredicate(format: "isSelected == true"), timeout: timeout)
    }
}
