import XCTest

/// Goes through Settings by tapping, as a person would, to set up the pretend Virgin and Sky boxes.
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
        // The Sky test leaves the pretend TV on another input.
        tap(app.buttons["Inputs"].firstMatch)
        tap(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Virgin TV'")).firstMatch)
        XCTAssert(app.buttons["Virgin home"].waitForExistence(timeout: 30), "The remote isn't controlling the box")
        tap(app.buttons["7"])
        sleep(3)
        picture("remote")
    }

    func testSkyBox() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-testTVs", "127.0.0.1"]
        app.launch()

        tap(app.buttons["App settings"])
        tap(app.cells.descendants(matching: .any)["Living Room"].firstMatch)
        let find = app.buttons["Find my Sky Q box"]
        XCTAssert(find.waitForExistence(timeout: 60), "No Sky section")
        for _ in 0..<5 where !find.isHittable { app.swipeUp() }
        find.tap()
        let address = app.textFields["Or type its address"]
        XCTAssert(address.waitForExistence(timeout: 90), "The search didn't end")
        picture("sky-search")
        app.swipeUp()
        address.tap()
        address.typeText("127.0.0.6")
        tap(app.buttons["Use this Sky address"])
        XCTAssert(app.cells.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'BBC One HD' OR value CONTAINS 'BBC One HD'"))
            .firstMatch.waitForExistence(timeout: 60), "The box's channel didn't show")
        picture("sky-settings")

        tap(app.navigationBars.buttons.element(boundBy: 0))
        tap(app.buttons["Done"])
        // The pretend TV starts on another input, so put it on the Sky one as the app's own list does.
        tap(app.buttons["Inputs"].firstMatch)
        tap(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Sky Q'")).firstMatch)
        XCTAssert(app.buttons["Sky home"].waitForExistence(timeout: 30), "The remote isn't controlling the box")
        for key in ["4", "0", "1", "Guide", "Channel up"] { tap(app.buttons[key].firstMatch) }
        sleep(8)
        picture("sky-remote")
        tap(app.buttons["More keys"])
        tap(app.buttons["Sky options"])
        sleep(3)
        picture("sky-more")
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
