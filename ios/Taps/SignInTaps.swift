import XCTest

/// Goes through Settings by tapping, as a person would, and signs in to the pretend Virgin page.
final class SignInTaps: XCTestCase {
    func testVirginSignIn() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-testTVs", "127.0.0.1", "-testVirgin", "http://127.0.0.5:8360"]
        app.launch()

        tap(app.buttons["App settings"])
        tap(app.cells.descendants(matching: .any)["Living Room"].firstMatch)
        tap(app.cells.descendants(matching: .any)["Sign in to Virgin"].firstMatch)
        XCTAssert(app.navigationBars["Virgin TV"].waitForExistence(timeout: 20), "The sign-in page didn't open")
        // It used to open and then close again by itself.
        sleep(6)
        XCTAssert(app.navigationBars["Virgin TV"].exists, "The sign-in page closed by itself")
        picture("sign-in")

        tap(app.webViews.buttons["Sign in here"])
        XCTAssert(app.cells.descendants(matching: .any).matching(NSPredicate(format: "label ENDSWITH 'Connected' OR value == 'Connected'"))
            .firstMatch.waitForExistence(timeout: 90), "Signing in didn't finish")
        picture("signed in")

        tap(app.navigationBars.buttons.element(boundBy: 0))
        tap(app.buttons["Done"])
        XCTAssert(app.buttons["Virgin home"].waitForExistence(timeout: 30), "The remote isn't controlling the box")
        tap(app.buttons["7"])
        sleep(3)
        picture("remote")
    }

    private func tap(_ element: XCUIElement) {
        XCTAssert(element.waitForExistence(timeout: 60), "Missing: \(element)")
        element.tap()
    }

    private func picture(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
