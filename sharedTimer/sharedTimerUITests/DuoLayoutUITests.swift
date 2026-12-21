import XCTest

/// iPhone Duo (1.0.17): the two pages and Stand. On the iPhone Duo simulator the real
/// hinge is driven through `XCUIDevice.shared.hinge` (`testDuoRealHinge…`); on other
/// iPhones DEBUG `-ForceDuoPosture` fakes a fold down the middle in landscape.
extension sharedTimerUITests {
    @MainActor
    private func importDuoTimer(_ app: XCUIApplication, label: String, seconds: Int) throws -> String {
        let id = UUID().uuidString
        var share = URLComponents(string: "https://mirrornotes.org/timer")!
        share.queryItems = [
            URLQueryItem(name: "id", value: id), URLQueryItem(name: "label", value: label),
            URLQueryItem(name: "end", value: String(Date().addingTimeInterval(TimeInterval(seconds)).timeIntervalSince1970)),
            URLQueryItem(name: "dur", value: String(seconds)), URLQueryItem(name: "kind", value: "timer"),
            URLQueryItem(name: "alarm", value: "0"), URLQueryItem(name: "vib", value: "0")
        ]
        app.open(try XCTUnwrap(share.url))
        let add = app.buttons["Add to My Timers"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        add.tap()
        if app.alerts.buttons["Not Now"].waitForExistence(timeout: 2) { app.alerts.buttons["Not Now"].tap() }
        return id
    }

    @MainActor
    private func duoShot(_ name: String) {
        sleep(1)
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    private func removeDuoTimer(_ app: XCUIApplication, id: String) {
        app.open(URL(string: "sharedtimer://timer/" + id)!)
        let delete = app.buttons["Delete"]
        if delete.waitForExistence(timeout: 5) {
            if !delete.isHittable { app.swipeUp() }
            delete.tap()
        }
    }

    @MainActor
    private func duoReadout(_ app: XCUIApplication) -> String {
        let readout = app.staticTexts["duoReadout"].firstMatch
        return readout.exists ? readout.label : ""
    }

    @MainActor
    private func duoTab(_ app: XCUIApplication, _ name: String) {
        let inBar = app.tabBars.buttons[name].firstMatch
        if inBar.waitForExistence(timeout: 3) { inBar.tap() } else { app.buttons[name].firstMatch.tap() }
    }

    /// The iPhone Duo simulator's real hinge, every posture in turn, with no forcing:
    /// closed, open flat, half open, flat, closed, flat. The pages must sit on each
    /// side of the real fold, Stand must show and work, and the pick must survive.
    @MainActor
    func testDuoRealHingeFoldsThroughEveryPosture() throws {
        guard let hinge = XCUIDevice.shared.hinge else { throw XCTSkip("no hinge: only the iPhone Duo has one") }
        continueAfterFailure = true
        hinge.angle = 0
        defer { hinge.angle = 0 }
        let app = XCUIApplication()
        app.launchArguments = ["-DuoReadout", "YES"]
        app.launch()
        let label = "Duo hinge"
        let id = try importDuoTimer(app, label: label, seconds: 900)
        XCTAssertTrue(duoReadout(app).hasSuffix("phone"), "closed is the phone: " + duoReadout(app))
        duoShot("Duo hinge · closed")

        // Open flat: the list on the left page, the pick on the right.
        hinge.angle = .pi
        sleep(2)
        XCTAssertTrue(duoReadout(app).hasSuffix("spread"), "open flat splits: " + duoReadout(app))
        let card = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        // The Duo's fold: 455 pt from the left, 40 pt wide (the division the simulator reports).
        let cardFrame = card.frame
        XCTAssertLessThanOrEqual(cardFrame.maxX, 456, "the card stays left of the fold: \(cardFrame)")
        XCTAssertGreaterThanOrEqual(cardFrame.minX, 0, "the list isn't pushed off the screen: \(cardFrame)")
        let title = app.staticTexts["Mine"].firstMatch
        XCTAssertGreaterThanOrEqual(title.frame.minX, 8, "Mine's title isn't clipped: \(title.frame)")
        card.tap()
        let delete = app.buttons["Delete"]
        XCTAssertTrue(delete.waitForExistence(timeout: 5), "the pick opens on the right page")
        XCTAssertGreaterThanOrEqual(delete.frame.minX, 494, "the detail stays right of the fold: \(delete.frame)")
        duoShot("Duo hinge · flat · Mine")
        for name in ["Shared", "History"] {
            duoTab(app, name)
            XCTAssertTrue(delete.waitForExistence(timeout: 5), "\(name) keeps the pick beside it")
            duoShot("Duo hinge · flat · " + name)
        }
        duoTab(app, "Mine")

        // Half open: the picked running timer stands.
        hinge.angle = .pi / 2
        let pause = app.buttons["standPause"]
        XCTAssertTrue(pause.waitForExistence(timeout: 5), "half open stands: " + duoReadout(app))
        XCTAssertGreaterThanOrEqual(pause.frame.minX, 494, "Stand's controls sit right of the fold: \(pause.frame)")
        duoShot("Duo hinge · half open · Stand")
        pause.tap()
        XCTAssertTrue(pause.label.contains("Resume"), pause.label)
        duoShot("Duo hinge · half open · Stand paused")
        pause.tap()

        // Flat again: back to the two pages with the same pick.
        hinge.angle = .pi
        XCTAssertTrue(delete.waitForExistence(timeout: 5), "flat again shows the two pages")
        XCTAssertFalse(pause.exists)
        XCTAssertTrue(card.exists, "the list is back beside it")

        // Closed: the phone, still on the picked timer.
        hinge.angle = 0
        sleep(2)
        XCTAssertTrue(duoReadout(app).hasSuffix("phone"), duoReadout(app))
        XCTAssertTrue(delete.waitForExistence(timeout: 5), "closing keeps the pick open")
        duoShot("Duo hinge · closed again")

        // Open again: the pick is still beside the list.
        hinge.angle = .pi
        XCTAssertTrue(delete.waitForExistence(timeout: 5))
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        duoShot("Duo hinge · flat again")

        hinge.angle = 0
        sleep(2)
        removeDuoTimer(app, id: id)
    }

    /// Open flat: tapping a card opens it on the right page and the list stays.
    @MainActor
    func testDuoOpenShowsTheListBesideThePickedTimer() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "the Duo is an iPhone; iPad keeps its own split")
        try XCTSkipIf(XCUIDevice.shared.hinge != nil, "the Duo runs testDuoRealHingeFoldsThroughEveryPosture instead")
        let app = XCUIApplication()
        app.launchArguments = ["-ForceDuoPosture", "open", "-DuoReadout", "YES"]
        app.launch()
        let label = "Duo pages"
        let id = try importDuoTimer(app, label: label, seconds: 900)
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        XCTAssertTrue(app.staticTexts["Choose a timer"].waitForExistence(timeout: 10), "the right page waits for a pick")
        let card = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        card.tap()
        XCTAssertTrue(app.buttons["Delete"].waitForExistence(timeout: 5), "the picked timer opens on the right page")
        XCTAssertTrue(card.exists, "the list stays beside it")
        duoShot("Duo · open · Mine")
        // The other tabs keep the pick on the right page.
        for name in ["Shared", "History"] {
            app.tabBars.buttons[name].firstMatch.tap()
            XCTAssertTrue(app.buttons["Delete"].waitForExistence(timeout: 5), "\(name) keeps the picked timer beside it")
            duoShot("Duo · open · " + name)
        }
        app.tabBars.buttons["Mine"].firstMatch.tap()
        // The New panel sits on the list's page, not across the fold.
        plusButton(app).tap()
        XCTAssertTrue(app.buttons["New Timer"].waitForExistence(timeout: 5))
        duoShot("Duo · open · New panel")
        plusButton(app).tap()
        removeDuoTimer(app, id: id)
    }

    /// Standing half open with a running timer picked: its Stand page, whose Pause works.
    @MainActor
    func testDuoStandingShowsTheStandPage() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "the Duo is an iPhone; iPad keeps its own split")
        try XCTSkipIf(XCUIDevice.shared.hinge != nil, "the Duo runs testDuoRealHingeFoldsThroughEveryPosture instead")
        let app = XCUIApplication()
        app.launchArguments = ["-ForceDuoPosture", "stand", "-DuoReadout", "YES"]
        app.launch()
        let label = "Duo stand"
        let id = try importDuoTimer(app, label: label, seconds: 900)
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        let card = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        card.tap()
        let pause = app.buttons["standPause"]
        XCTAssertTrue(pause.waitForExistence(timeout: 5), "a running timer stands")
        duoShot("Duo · standing · running")
        pause.tap()
        XCTAssertTrue(app.buttons["standPause"].label.contains("Resume"), app.buttons["standPause"].label)
        duoShot("Duo · standing · paused")
        app.buttons["standPause"].tap()
        // Back to one screen to remove it (standing hides the remove button).
        app.terminate()
        app.launchArguments = []
        app.launch()
        XCUIDevice.shared.orientation = .portrait
        removeDuoTimer(app, id: id)
    }
}
