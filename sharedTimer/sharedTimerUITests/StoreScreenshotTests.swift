import XCTest

/// App Store screenshots, style C (1.0.17): the real screens the store slides are
/// composed from. Skipped unless run by `fastlane/screenshot_source/store_c/shoot.sh`,
/// which seeds the timers (`seed.py`), sets the status bar and passes, through
/// xcodebuild's environment:
/// - `TEST_RUNNER_STORE_SHOTS_DIR`: where the captures go (PNG, plus `<name>.time`
///   for captures whose digits another picture must match);
/// - `TEST_RUNNER_STORE_SHOTS_LANG` / `_LOCALE` / `_TZ`: e.g. `en-GB`, `en_GB`,
///   `Europe/London` (the celebration names the time zone's city).
/// The seeded ids match `seed.py`.
final class StoreScreenshotTests: XCTestCase {
    private let ids = (pasta: "A1000000-0000-0000-0000-000000000001", laundry: "A1000000-0000-0000-0000-000000000002",
                       focus: "A1000000-0000-0000-0000-000000000003")
    private var out = ""
    private var env: [String: String] { ProcessInfo.processInfo.environment }

    override func setUpWithError() throws {
        continueAfterFailure = true
        guard let dir = env["STORE_SHOTS_DIR"], !dir.isEmpty else { throw XCTSkip("Store screenshots run only from shoot.sh") }
        out = dir.hasSuffix("/") ? dir : dir + "/"
        try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
    }

    private func app(_ arguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        var args = arguments
        if let lang = env["STORE_SHOTS_LANG"] { args += ["-AppleLanguages", "(\(lang))"] }
        if let locale = env["STORE_SHOTS_LOCALE"] { args += ["-AppleLocale", locale] }
        app.launchArguments = args
        if let zone = env["STORE_SHOTS_TZ"] { app.launchEnvironment["TZ"] = zone }
        return app
    }

    private func save(_ name: String, settle: UInt32 = 2, stamp: Bool = false) {
        sleep(settle)
        let time = Date().timeIntervalSince1970
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: out + name + ".png"))
        if stamp { try? String(time).write(toFile: out + name + ".time", atomically: true, encoding: .utf8) }
    }

    /// System alerts (notifications, "Open in Timer?") come in the locale's language:
    /// tap each one's last button, which is Allow / Open.
    private func allowAlerts() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for _ in 0..<3 {
            let alert = springboard.alerts.firstMatch
            guard alert.waitForExistence(timeout: 2), alert.buttons.count > 0 else { return }
            alert.buttons.element(boundBy: alert.buttons.count - 1).tap()
        }
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    /// Opens a timer in the running app. `app.open` relaunches it (seen by pid), and the
    /// relaunch drops the language and time zone given at launch.
    private func openTimer(_ id: String) {
        XCUIDevice.shared.system.open(URL(string: "sharedtimer://timer/" + id)!)
        allowAlerts()
    }

    private func openShare(_ app: XCUIApplication, timer id: String) -> Bool {
        openTimer(id)
        // By identifier: the label is translated (seed.py answers the name prompt).
        let share = app.buttons["ShareTimer"].firstMatch
        guard share.waitForExistence(timeout: 10) else { return false }
        share.tap()
        return true
    }

    private func openShowOnScreen(_ app: XCUIApplication) -> Bool {
        guard openShare(app, timer: ids.pasta) else { return false }
        if app.buttons["SendInvite"].waitForExistence(timeout: 8) {
            let other = app.buttons["otherWaysToShare"]
            for _ in 0..<3 where !other.isHittable { app.swipeUp() }
            other.tap()
        }
        let show = app.buttons["ShowOnScreen"]
        guard show.waitForExistence(timeout: 10) else { return false }
        show.tap()
        return app.buttons["StartDisplay"].waitForExistence(timeout: 5)
    }

    private func celebration(_ name: String) {
        let party = app(["-SeedCelebration", "6", "-CelebrationShowsMidnight"])
        party.launch()
        XCTAssertTrue(party.buttons["celebrationDone"].waitForExistence(timeout: 30), "the celebration didn't show")
        save(name, settle: 2)
        party.terminate()
    }

    /// iPhone 6.9" (1320×2868): mine, people, focus, show-sheet (+ time), celebration.
    func testIPhoneStoreScreens() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "iPhone set")
        XCUIDevice.shared.orientation = .portrait
        let list = app(["-SeedJoined", ids.laundry])
        list.launch(); allowAlerts(); allowAlerts()
        XCTAssertTrue(list.staticTexts["Pasta"].firstMatch.waitForExistence(timeout: 10))
        save("mine")
        openTimer(ids.focus)
        save("focus")
        list.terminate()

        let people = app(["-SeedPeople", ids.laundry, "people"])
        people.launch()
        if openShare(people, timer: ids.laundry) { save("people") } else { XCTFail("People didn't open") }
        people.terminate()

        let show = app(["-ForcePiPRow"])
        show.launch(); allowAlerts()
        if openShowOnScreen(show) { save("show-sheet", stamp: true) } else { XCTFail("Show on Screen didn't open") }
        show.terminate()

        celebration("celebration")
    }

    /// iPad Pro 13" landscape (2752×2064, the capture is the portrait framebuffer):
    /// mine (three columns, Pasta picked), people, focus, show (Show on Screen), celebration.
    func testIPadStoreScreens() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad set")
        XCUIDevice.shared.orientation = .landscapeLeft
        let list = app(["-SeedJoined", ids.laundry])
        list.launch(); allowAlerts(); allowAlerts()
        XCTAssertTrue(list.staticTexts["Pasta"].firstMatch.waitForExistence(timeout: 10))
        openTimer(ids.pasta)
        save("mine")
        openTimer(ids.focus)
        save("focus")
        list.terminate()

        let people = app(["-SeedPeople", ids.laundry, "people"])
        people.launch()
        if openShare(people, timer: ids.laundry) { save("people") } else { XCTFail("People didn't open") }
        people.terminate()

        let show = app(["-ForcePiPRow"])
        show.launch(); allowAlerts()
        if openShowOnScreen(show) {
            show.buttons["StartDisplay"].tap()
            XCTAssertTrue(element(show, "DisplayLayout-corner").waitForExistence(timeout: 5))
            save("show", settle: 3)
        } else { XCTFail("Show on Screen didn't open") }
        show.terminate()

        celebration("celebration")
    }
}
