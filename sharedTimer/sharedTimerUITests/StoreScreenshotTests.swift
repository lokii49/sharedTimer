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
        // STORE_SHOTS_CLOCK_TZ (the Duo run): one afternoon clock for every language's
        // screens; the celebration keeps the language's own city (`celebration`).
        if let zone = [env["STORE_SHOTS_CLOCK_TZ"], env["STORE_SHOTS_TZ"]].compactMap({ $0 }).first(where: { !$0.isEmpty }) { app.launchEnvironment["TZ"] = zone }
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

    /// Laundry's People sheet. Share's tap sometimes opened nothing and the detail screen
    /// was saved as the People slide (zh-Hans and pt-BR iPad, 2026-12-28): wait for the
    /// sheet's list, tap again, and keep the screen when it never opens.
    private func openPeople(_ app: XCUIApplication) -> Bool {
        guard openShare(app, timer: ids.laundry) else { return false }
        let list = element(app, "peopleList")
        for _ in 0..<3 {
            if list.waitForExistence(timeout: 6) { return true }
            let share = app.buttons["ShareTimer"].firstMatch
            if share.exists, share.isHittable { share.tap() }
        }
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.name = "People didn't open"; shot.lifetime = .keepAlways; add(shot)
        return false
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
        if let zone = env["STORE_SHOTS_TZ"] { party.launchEnvironment["TZ"] = zone }
        party.launch()
        XCTAssertTrue(party.buttons["celebrationDone"].waitForExistence(timeout: 30), "the celebration didn't show")
        // Play the confetti again from the top: on a loaded Mac the first play had fallen
        // by the capture (pt-BR and es-MX iPad, 2026-12-28).
        let again = party.buttons["celebrationPlayAgain"]
        if again.exists, again.isHittable { again.tap() }
        save(name, settle: 2)
        party.terminate()
    }

    /// Opens the seeded Ready at plan from its row at the top of Mine (1.0.18).
    private func openPlan(_ app: XCUIApplication) -> Bool {
        let row = element(app, "planRow-Dinner")
        guard row.waitForExistence(timeout: 10) else { return false }
        // A tap while the list still settled opened nothing (Arabic iPhone, Bengali iPad,
        // 2026-12-28): tap again, and keep the screen when it never opens.
        for _ in 0..<3 {
            if row.exists, row.isHittable { row.tap() }
            if element(app, "planStartNow").waitForExistence(timeout: 6) { return true }
        }
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.name = "plan didn't open"; shot.lifetime = .keepAlways; add(shot)
        return false
    }

    /// iPhone 6.9" (1320×2868): mine, plan, people, focus, show-sheet (+ time), celebration.
    func testIPhoneStoreScreens() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "iPhone set")
        XCUIDevice.shared.orientation = .portrait
        let list = app(["-SeedJoined", ids.laundry])
        list.launch(); allowAlerts(); allowAlerts()
        XCTAssertTrue(list.staticTexts["Pasta"].firstMatch.waitForExistence(timeout: 10))
        save("mine")
        if openPlan(list) { save("plan") } else { XCTFail("the plan didn't open") }
        list.terminate()
        let again = app()
        again.launch()
        XCTAssertTrue(again.staticTexts["Pasta"].firstMatch.waitForExistence(timeout: 10))
        openTimer(ids.focus)
        save("focus")
        again.terminate()

        let people = app(["-SeedPeople", ids.laundry, "people"])
        people.launch()
        if openPeople(people) { save("people") } else { XCTFail("People didn't open") }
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
        if openPlan(list) { save("plan") } else { XCTFail("the plan didn't open") }
        list.terminate()
        let again = app(["-SeedJoined", ids.laundry])
        again.launch()
        XCTAssertTrue(again.staticTexts["Pasta"].firstMatch.waitForExistence(timeout: 10))
        openTimer(ids.pasta)
        save("mine")
        openTimer(ids.focus)
        save("focus")
        again.terminate()

        let people = app(["-SeedPeople", ids.laundry, "people"])
        people.launch()
        if openPeople(people) { save("people") } else { XCTFail("People didn't open") }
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

    // MARK: - iMessage (owner's pick B, 2026-12-24)

    /// The Messages extension, in the simulator's own Messages app (its demo chats start
    /// fresh at every launch): `imessage-share` (the compose sheet listing the seeded
    /// timers) and `imessage-watch` (Pasta sent as an App Card, then opened). iPhone
    /// portrait and iPad portrait. Run by `fastlane/screenshot_source/store_c/imessage.sh`,
    /// which marks Messages' first-run sheet seen. Messages' own buttons are matched by
    /// their English labels, so this runs in English only.
    func testIMessageScreens() throws {
        XCUIDevice.shared.orientation = .portrait
        let sms = XCUIApplication(bundleIdentifier: "com.apple.MobileSMS")
        sms.terminate(); sms.launch()
        let wide = sms.windows.firstMatch.frame.width > 700

        let chat = sms.staticTexts.matching(NSPredicate(format: "label CONTAINS '564-8583'")).firstMatch
        XCTAssertTrue(chat.waitForExistence(timeout: 15), "the demo chat isn't there")
        for _ in 0..<5 where !chat.isHittable {  // a first-run sheet or the keyboard's own
            let hide = sms.keyboards.buttons["Hide keyboard"].firstMatch
            let ok = sms.buttons.matching(NSPredicate(format: "label IN {'OK', 'Continue', 'Not Now'}")).allElementsBoundByIndex.first { $0.isHittable }
            if hide.exists && hide.isHittable { hide.tap() } else { ok?.tap() }
            sleep(2)
        }
        chat.tap(); sleep(2)

        // Timer in the apps drawer: a grid on iPhone, a lazily built popover list on iPad.
        sms.buttons["add"].firstMatch.tap(); sleep(2)
        let ours = sms.cells.matching(NSPredicate(format: "identifier CONTAINS 'sharedTimerMessages'")).firstMatch
        var timer = ours.exists ? ours : any(sms, "Timer")
        for _ in 0..<6 where !(timer.exists && timer.isHittable) {
            if wide {  // drag the list by coordinates: a swipe on a cell can open it
                let cells = sms.cells.matching(NSPredicate(format: "identifier CONTAINS 'MSMessageExtensionBalloonPlugin'")).allElementsBoundByIndex.filter { $0.isHittable }
                guard let first = cells.first, let last = cells.last, cells.count > 2 else { break }
                last.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                    .press(forDuration: 0.05, thenDragTo: first.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)), withVelocity: .default, thenHoldForDuration: 0.3)
            } else {
                let more = any(sms, "More")
                if more.exists && more.isHittable { more.tap() } else { sms.swipeUp() }
            }
            sleep(1)
            timer = ours.exists ? ours : any(sms, "Timer")
        }
        guard timer.exists else { return XCTFail("Timer isn't in the apps drawer") }
        timer.tap(); sleep(4)
        let grabber = sms.buttons["Sheet Grabber"].firstMatch
        func expand() {  // iPhone: the half sheet to full height (the iPad popover has none)
            guard !wide, grabber.waitForExistence(timeout: 5) else { return }
            grabber.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .press(forDuration: 0.2, thenDragTo: sms.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.05)))
            sleep(3)
        }
        expand()
        XCTAssertTrue(any(sms, "Share a running timer").waitForExistence(timeout: 10), "the compose sheet didn't open")
        save("imessage-share")

        // Pasta as an App Card. Without iCloud the simulator can only send a copy.
        let pasta = sms.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Pasta'")).firstMatch
        guard pasta.waitForExistence(timeout: 5) else { return XCTFail("Pasta isn't listed") }
        pasta.tap(); sleep(3)
        let card = sms.buttons["App Card"].firstMatch
        if card.waitForExistence(timeout: 5) { card.tap(); sleep(1) } else { XCTFail("no App Card choice") }
        sms.buttons["Share"].firstMatch.tap()
        let copy = sms.buttons["Send a Copy Anyway"]
        if copy.waitForExistence(timeout: 25) { copy.tap() }
        let send = sms.buttons.matching(NSPredicate(format: "identifier ==[c] 'sendButton' OR label ==[c] 'Send'")).firstMatch
        guard send.waitForExistence(timeout: 10) else { return XCTFail("nothing staged to send") }
        send.tap(); sleep(3)
        sms.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.3)).tap(); sleep(2)

        let bubble = sms.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Pasta'")).allElementsBoundByIndex.last
        guard let bubble, bubble.exists else { return XCTFail("the card isn't in the chat") }
        bubble.tap(); sleep(5)
        // The extension asks for notifications the first time it shows a running timer.
        for alerts in [XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts, sms.alerts] {
            let allow = alerts.buttons["Allow"].firstMatch
            if allow.waitForExistence(timeout: 2) { allow.tap(); sleep(2) }
        }
        expand()
        XCTAssertTrue(any(sms, "Send update").waitForExistence(timeout: 10), "the card didn't open")
        save("imessage-watch")
        sms.terminate()
    }

    private func any(_ app: XCUIApplication, _ label: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label ==[c] %@", label)).firstMatch
    }

    #if compiler(>=6.4)
    /// iPhone Duo (1.0.18), through the Duo simulator's real hinge: open flat (951×669 pt,
    /// 2853×2007; the capture is the portrait framebuffer) mine (Pasta picked), plan, focus,
    /// people, show (Show on Screen's two halves), celebration; then show-bent (the hinge
    /// half open) and closed-mine (the cover). `XCUIDevice.hinge` is new in Xcode 27.
    func testDuoStoreScreens() throws {
        guard let hinge = XCUIDevice.shared.hinge else { throw XCTSkip("no hinge: only the iPhone Duo has one") }
        hinge.angle = .pi
        defer { hinge.angle = .pi }
        sleep(2)
        let list = app(["-SeedJoined", ids.laundry])
        list.launch(); allowAlerts(); allowAlerts()
        XCTAssertTrue(list.staticTexts["Pasta"].firstMatch.waitForExistence(timeout: 10))
        openTimer(ids.pasta)
        save("open-mine")
        if openPlan(list) { save("open-plan") } else { XCTFail("the plan didn't open") }
        list.terminate()
        let again = app()
        again.launch()
        XCTAssertTrue(again.staticTexts["Pasta"].firstMatch.waitForExistence(timeout: 10))
        openTimer(ids.focus)
        save("open-focus")
        again.terminate()

        let people = app(["-SeedPeople", ids.laundry, "people"])
        people.launch()
        if openPeople(people) { save("open-people") } else { XCTFail("People didn't open") }
        people.terminate()

        let show = app()
        show.launch(); allowAlerts()
        if openShowOnScreen(show) {
            show.buttons["StartDisplay"].tap()
            if show.descendants(matching: .any)["DisplayStandPane"].waitForExistence(timeout: 10) {
                save("open-show", settle: 3)
                hinge.angle = .pi * 0.62
                save("show-bent", settle: 3)
                hinge.angle = .pi
                sleep(2)
            } else { XCTFail("Show on Screen's halves didn't show") }
        } else { XCTFail("Show on Screen didn't open") }
        show.terminate()

        celebration("open-celebration")

        hinge.angle = 0
        sleep(3)
        let cover = app()
        cover.launch()
        XCTAssertTrue(cover.staticTexts["Pasta"].firstMatch.waitForExistence(timeout: 10))
        save("closed-mine")
        cover.terminate()
    }
    #endif
}
