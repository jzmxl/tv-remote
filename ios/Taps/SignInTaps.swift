import XCTest

/// Uses the app by tapping, as a person would: the dial and the TVs, and then setting up the pretend Virgin and Sky boxes.
final class SignInTaps: XCTestCase {
    func testDial() {
        let app = start(["-testTVs", "127.0.0.1,127.0.0.2"])
        XCTAssert(app.buttons["OK"].waitForExistence(timeout: 60), "No dial")
        sleep(8)
        for name in ["Up", "Right", "OK"] { press(app.buttons[name]) }
        // From the top of the dial round to its right side, as a volume knob is turned.
        let top = middle(app.buttons["Up"]), right = middle(app.buttons["Right"])
        top.press(forDuration: 0.02, thenDragTo: right, withVelocity: 260, thenHoldForDuration: 0.6)
        picture("dial")
        sleep(2)
        // Five quarter turns down is more than either TV has left, so both must stop at nought.
        for _ in 0..<5 { right.press(forDuration: 0.02, thenDragTo: top, withVelocity: 260, thenHoldForDuration: 0.2) }
        picture("silent")
        for name in ["Up", "Guide", "Open Jellyfin"] { middle(app.buttons[name]).press(forDuration: 0.25) ; usleep(700_000) }
        // Along the bar and back, with the lens.
        let first = middle(app.buttons["Remote"]), last = middle(app.buttons["Quick"])
        first.press(forDuration: 0.1, thenDragTo: last, withVelocity: 220, thenHoldForDuration: 0.5)
        sleep(1)
        XCTAssert(app.buttons["Quick"].isSelected, "Sliding along the bar didn't open Quick")
        last.press(forDuration: 0.1, thenDragTo: first, withVelocity: 500, thenHoldForDuration: 0.2)
        sleep(1)
        XCTAssert(app.buttons["Remote"].isSelected, "Sliding back didn't open Remote")

        // Turning one TV away leaves the other in control.
        let far = app.buttons["Bedroom"]
        XCTAssert(far.isSelected, "Both TVs should start in control")
        press(far)
        sleep(1)
        XCTAssertFalse(app.buttons["Bedroom"].isSelected, "The TV didn't turn away")
        // It may have been muted already.
        tap(app.buttons.matching(NSPredicate(format: "label IN {'Mute', 'Unmute'}")).firstMatch)
        sleep(1)
        picture("one-tv")
        // Turning the last one away brings the other round.
        press(app.buttons["Living Room"])
        sleep(1)
        XCTAssert(app.buttons["Bedroom"].isSelected && !app.buttons["Living Room"].isSelected, "The other TV didn't turn round")
        tap(app.buttons["Power"])
        sleep(2)
        picture("off")
        for name in ["Numbers", "Touchpad", "Quick", "Remote"] {
            press(app.buttons[name])
            sleep(1)
            XCTAssert(app.buttons[name].isSelected, "\(name) didn't open")
        }
    }

    func testVirginSignIn() {
        let app = start(["-testTVs", "127.0.0.1", "-testVirgin", "http://127.0.0.5:8360"])
        tap(app.buttons["App settings"])
        tap(app.cells.descendants(matching: .any)["Living Room"].firstMatch)
        tap(app.cells.descendants(matching: .any)["Sign in to Virgin"].firstMatch)
        XCTAssert(app.navigationBars["Virgin TV"].waitForExistence(timeout: 20), "The sign-in page didn't open")
        // It used to open and then close again by itself.
        sleep(6)
        XCTAssert(app.navigationBars["Virgin TV"].exists, "The sign-in page closed by itself")
        picture("sign-in")

        // A web page can miss a tap while it is still loading, so tap again if it is still there.
        let signIn = app.webViews.buttons["Sign in here"]
        tap(signIn)
        for _ in 0..<4 where !signIn.waitForNonExistence(timeout: 8) { signIn.tap() }
        XCTAssert(app.cells.descendants(matching: .any).matching(NSPredicate(format: "label ENDSWITH 'Connected' OR value == 'Connected'"))
            .firstMatch.waitForExistence(timeout: 90), "Signing in didn't finish")
        picture("signed in")

        tap(app.navigationBars.buttons.element(boundBy: 0))
        tap(app.buttons["Done"])
        // The Sky test leaves the pretend TV on another input.
        input("Virgin TV", in: app)
        XCTAssert(app.buttons["Virgin home"].waitForExistence(timeout: 30), "The remote isn't controlling the box")
        press(app.buttons["Numbers"])
        tap(app.buttons["7"])
        picture("typed")
        sleep(3)
        power("Virgin", in: app)
    }

    func testSkyBox() {
        let app = start(["-testTVs", "127.0.0.1"])
        tap(app.buttons["App settings"])
        tap(app.cells.descendants(matching: .any)["Living Room"].firstMatch)
        let find = app.buttons["Find my Sky Q box"]
        XCTAssert(find.waitForExistence(timeout: 60), "No Sky section")
        for _ in 0..<5 where !find.isHittable { app.swipeUp() }
        find.tap()
        let address = app.textFields["Or type its address"]
        XCTAssert(address.waitForExistence(timeout: 90), "The search didn't end")
        app.swipeUp()
        address.tap()
        address.typeText("127.0.0.6")
        tap(app.buttons["Use this Sky address"])
        XCTAssert(app.cells.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'BBC One HD' OR value CONTAINS 'BBC One HD'"))
            .firstMatch.waitForExistence(timeout: 60), "The box's channel didn't show")
        picture("sky-settings")

        tap(app.navigationBars.buttons.element(boundBy: 0))
        tap(app.buttons["Done"])
        input("Sky Q", in: app)
        XCTAssert(app.buttons["Sky home"].waitForExistence(timeout: 30), "The remote isn't controlling the box")
        press(app.buttons["Numbers"])
        for key in ["4", "0", "1"] { tap(app.buttons[key].firstMatch) }
        sleep(1)
        press(app.buttons["Remote"])
        sleep(1)
        for key in ["Guide", "Channel up"] { tap(app.buttons[key].firstMatch) }
        sleep(8)
        picture("sky-remote")
        tap(app.buttons["More keys"])
        tap(app.buttons["Sky options"])
        sleep(2)
        app.swipeDown(velocity: .fast)
        sleep(1)
        power("Sky", in: app)
        picture("sky-asleep")
    }

    private func start(_ arguments: [String]) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
        return app
    }

    /// The pretend TV starts on something else, so change its input as the app's own list does.
    private func input(_ name: String, in app: XCUIApplication) {
        tap(app.buttons["Apps and inputs"].firstMatch)
        tap(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch)
    }

    /// Turns a box off with its own key, and waits until the app says that it is asleep.
    private func power(_ brand: String, in app: XCUIApplication) {
        let key = app.buttons[brand + " box power"].firstMatch
        XCTAssert(key.waitForExistence(timeout: 20), "No power key for the \(brand) box")
        XCTAssertEqual(key.value as? String, "On")
        key.tap()
        expectation(for: NSPredicate(format: "value == 'Asleep'"), evaluatedWith: key)
        waitForExpectations(timeout: 25)
    }

    private func tap(_ element: XCUIElement) {
        XCTAssert(element.waitForExistence(timeout: 60), "Missing: \(element)")
        element.tap()
    }

    private func middle(_ element: XCUIElement) -> XCUICoordinate { element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)) }

    /// Touches the middle of something that is drawn as one piece, like the dial.
    private func press(_ element: XCUIElement) {
        XCTAssert(element.waitForExistence(timeout: 60), "Missing: \(element)")
        middle(element).tap()
        usleep(400_000)
    }

    private func picture(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
