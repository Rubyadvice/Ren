import XCTest

/// Drives the installed simulator app through its normal address field.
@MainActor
final class ViewportTests: XCTestCase {
    private let app = XCUIApplication(bundleIdentifier: "local.liquid-glass.browser.ios")

    private func openFixture(dockAtTop: Bool = false) -> XCUIElement {
        continueAfterFailure = false
        app.launch()
        let field = app.textFields.matching(NSPredicate(format: "label BEGINSWITH 'Address and search'")).firstMatch
        if !field.waitForExistence(timeout: 2) {
            app.buttons["New Tab"].firstMatch.tap()
        }
        if dockAtTop {
            app.buttons["Browser menu"].firstMatch.tap()
            let move = app.descendants(matching: .any)["Move Toolbar to Top"].firstMatch
            XCTAssertTrue(move.waitForExistence(timeout: 2))
            move.tap()
        }
        field.tap()
        field.typeText("http://127.0.0.1:18746/\n")
        let page = app.webViews.firstMatch
        let header = page.buttons["Header action"]
        XCTAssertTrue(header.waitForExistence(timeout: 10))
        XCTAssertGreaterThan(page.frame.minY, app.frame.minY)
        XCTAssertEqual(header.frame.minY, page.frame.minY, accuracy: 2)

        XCTAssertTrue(page.staticTexts["Edges visible"].waitForExistence(timeout: 2))
        return page
    }

    func testReachableEdges() {
        let page = openFixture()
        func tap(_ label: String) {
            let control = page.buttons[label]
            XCTAssertTrue(control.isHittable, label)
            control.tap()
            XCTAssertTrue(page.buttons[label + " OK"].waitForExistence(timeout: 2), label)
        }
        tap("Header action")
        tap("Story first")
        page.buttons["Story two"].swipeLeft()
        tap("Story last")
        tap("Home action")
        page.swipeUp()
        page.swipeUp()
        tap("End action")
        page.swipeDown()
        page.swipeDown()
        XCTAssertTrue(page.buttons["Story last OK"].isHittable)
        tap("Next action")

        app.buttons["New Tab"].firstMatch.tap()
        let tabs = app.buttons.matching(NSPredicate(format: "label ENDSWITH 'open tabs'")).firstMatch
        tabs.tap()
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'Viewport check' AND NOT (label BEGINSWITH 'Close')")).firstMatch.tap()
        XCTAssertTrue(page.buttons["Header action OK"].waitForExistence(timeout: 3))
        XCTAssertTrue(page.buttons["Story last OK"].isHittable)
    }

    func testTopDockAndRotation() {
        let page = openFixture(dockAtTop: true)
        XCTAssertGreaterThan(page.frame.minY, app.buttons["Browser menu"].firstMatch.frame.maxY)
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        XCTAssertTrue(page.buttons["Header action"].isHittable)
        XCTAssertTrue(page.buttons["Next action"].isHittable)
        XCTAssertTrue(page.staticTexts["Edges visible"].waitForExistence(timeout: 2))
    }
}
