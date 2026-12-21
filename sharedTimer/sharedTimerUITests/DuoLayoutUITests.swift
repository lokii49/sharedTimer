import XCTest

/// iPhone Duo (1.0.17): the two pages and Stand, driven by DEBUG `-ForceDuoPosture`
/// (a fake fold down the middle) on an iPhone in landscape. The real fold, the hinge
/// and the Duo's open screen are device checks: the simulator shows only the cover.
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

    /// Open flat: tapping a card opens it on the right page and the list stays.
    @MainActor
    func testDuoOpenShowsTheListBesideThePickedTimer() throws {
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
        removeDuoTimer(app, id: id)
    }

    /// Standing half open with a running timer picked: its Stand page, whose Pause works.
    @MainActor
    func testDuoStandingShowsTheStandPage() throws {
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
