import XCTest

/// iPhone Duo (1.0.17), on the iPhone Duo simulator's real hinge
/// (`XCUIDevice.shared.hinge.angle`, radians: 0 closed, π flat); skipped on any device
/// without one. Open, each tab is its list beside the picked timer in Apple's split
/// arrangement. The simulator's open screen is 951 pt wide; its fold, while bent, runs
/// from 455 to 495.
/// `XCUIDevice.hinge` is new in Xcode 27: older Xcodes (CI's) build without these tests.
#if compiler(>=6.4)
extension sharedTimerUITests {
    private static let foldStart: CGFloat = 455
    private static let foldEnd: CGFloat = 495
    private static let openWidth: CGFloat = 951

    @MainActor
    private func importDuoTimer(_ app: XCUIApplication, label: String, seconds: Int, alarm: Bool = false) throws -> String {
        let id = UUID().uuidString
        var share = URLComponents(string: "https://mirrornotes.org/timer")!
        share.queryItems = [
            URLQueryItem(name: "id", value: id), URLQueryItem(name: "label", value: label),
            URLQueryItem(name: "end", value: String(Date().addingTimeInterval(TimeInterval(seconds)).timeIntervalSince1970)),
            URLQueryItem(name: "dur", value: String(seconds)), URLQueryItem(name: "kind", value: "timer"),
            URLQueryItem(name: "alarm", value: alarm ? "1" : "0"), URLQueryItem(name: "vib", value: "0")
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

    /// The Duo puts the tab bar in a rail on the side, not always a tab bar element.
    @MainActor
    private func duoTab(_ app: XCUIApplication, _ name: String) {
        let inBar = app.tabBars.buttons[name].firstMatch
        if inBar.waitForExistence(timeout: 3) { inBar.tap() } else { app.buttons[name].firstMatch.tap() }
    }

    @MainActor
    private func duoPlus(_ app: XCUIApplication) -> XCUIElement {
        let inBar = plusButton(app)
        if inBar.exists { return inBar }
        return app.buttons.matching(NSPredicate(format: "label IN %@", ["New", "Close"])).firstMatch
    }

    @MainActor
    /// The list's card: its label starts with the timer's name and goes on (the time
    /// left). The detail's title is the name alone, and would match too.
    private func duoCard(_ app: XCUIApplication, _ label: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@ AND label != %@", label, label)).firstMatch
    }

    /// Closed, flat, bent, flat, closed, flat: the list and the picked timer sit on each
    /// side of the middle flat and clear of the fold bent, the pick survives every
    /// move, and Shared and History keep it beside their lists.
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
        duoShot("Duo · closed")

        // Flat: list | timer meeting at the middle, nothing kept off the centre.
        hinge.angle = .pi
        sleep(2)
        XCTAssertTrue(duoReadout(app).hasSuffix("spread"), "open flat splits: " + duoReadout(app))
        let card = duoCard(app, label)
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        let middle = Self.openWidth / 2
        XCTAssertLessThanOrEqual(card.frame.maxX, middle + 1, "the card stays in the left pane: \(card.frame)")
        XCTAssertGreaterThanOrEqual(card.frame.minX, 0, "the list isn't pushed off the screen: \(card.frame)")
        XCTAssertTrue(app.staticTexts["Choose a timer"].exists, "the right pane waits for a pick")
        card.tap()
        let delete = app.buttons["Delete"]
        XCTAssertTrue(delete.waitForExistence(timeout: 5), "the pick opens in the right pane")
        XCTAssertGreaterThanOrEqual(delete.frame.minX, middle - 1, "the timer is in the right pane: \(delete.frame)")
        duoShot("Duo · flat · Mine")
        for name in ["Shared", "History"] {
            duoTab(app, name)
            XCTAssertTrue(delete.waitForExistence(timeout: 5), "\(name) keeps the pick beside it")
            duoShot("Duo · flat · " + name)
        }
        duoTab(app, "Mine")

        // Bent: both panes step clear of the fold, the same screen otherwise.
        hinge.angle = .pi / 2
        sleep(2)
        XCTAssertTrue(duoReadout(app).hasSuffix("spread"), duoReadout(app))
        XCTAssertLessThanOrEqual(card.frame.maxX, Self.foldStart + 1, "the card stays left of the fold: \(card.frame)")
        XCTAssertGreaterThanOrEqual(delete.frame.minX, Self.foldEnd, "the timer stays right of the fold: \(delete.frame)")
        duoShot("Duo · bent · Mine")

        // Flat again, then closed: the pick stays open.
        hinge.angle = .pi
        XCTAssertTrue(delete.waitForExistence(timeout: 5))
        XCTAssertTrue(card.exists, "the list is still beside it")
        duoTab(app, "History")
        hinge.angle = 0
        sleep(2)
        XCTAssertTrue(duoReadout(app).hasSuffix("phone"), duoReadout(app))
        XCTAssertTrue(delete.waitForExistence(timeout: 5), "closing on History keeps the pick open, in Mine")
        duoShot("Duo · closed again")

        // Open again: the pick is still beside the list.
        hinge.angle = .pi
        XCTAssertTrue(delete.waitForExistence(timeout: 5))
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        duoShot("Duo · flat again")

        hinge.angle = 0
        sleep(2)
        removeDuoTimer(app, id: id)
    }

    /// Launched already open or bent, every angle logged, and what floats over the
    /// panes (the New panel, the Undo toast, the Time's up banner) kept to the list's
    /// pane, flat and bent. The log is attached as the run's report.
    @MainActor
    func testDuoRealHingeLaunchAnglesAndFloatingPieces() throws {
        guard let hinge = XCUIDevice.shared.hinge else { throw XCTSkip("no hinge: only the iPhone Duo has one") }
        continueAfterFailure = true
        defer { hinge.angle = 0 }
        var log = ""
        let app = XCUIApplication()
        app.launchArguments = ["-DuoReadout", "YES"]

        for (name, angle) in [("flat", CGFloat.pi), ("bent", CGFloat.pi / 2)] {
            hinge.angle = angle
            app.launch()
            sleep(2)
            XCTAssertTrue(duoReadout(app).hasSuffix("spread"), "launched \(name), it splits: " + duoReadout(app))
            log += "launched \(name): \(duoReadout(app))\n"
            duoShot("Duo · launched " + name)
            app.terminate()
        }

        hinge.angle = .pi
        app.launch()
        let label = "Duo pieces"
        let id = try importDuoTimer(app, label: label, seconds: 900)
        for degrees in [10, 30, 60, 90, 120, 150, 170, 179, 180] {
            hinge.angle = CGFloat(degrees) * .pi / 180
            sleep(2)
            log += "\(degrees)°: \(duoReadout(app))\n"
        }

        for (name, angle, edge) in [("flat", CGFloat.pi, Self.openWidth / 2), ("bent", CGFloat.pi / 2, Self.foldStart)] {
            hinge.angle = angle
            sleep(2)
            duoTab(app, "Mine")
            duoPlus(app).tap()
            let newTimer = app.buttons["New Timer"]
            XCTAssertTrue(newTimer.waitForExistence(timeout: 5), "the New panel opens " + name)
            XCTAssertLessThanOrEqual(newTimer.frame.maxX, edge + 1, "the New panel stays on the list's pane \(name): \(newTimer.frame)")
            duoShot("Duo · New panel · " + name)
            duoPlus(app).tap()
            sleep(1)
        }

        // The Undo toast after removing it, bent.
        removeDuoTimer(app, id: id)
        let undo = app.buttons["Undo"].firstMatch
        XCTAssertTrue(undo.waitForExistence(timeout: 5))
        XCTAssertLessThanOrEqual(undo.frame.maxX, Self.foldStart + 1, "the toast keeps off the fold: \(undo.frame)")
        duoShot("Duo · Undo toast · bent")
        sleep(13)

        // A 20 s timer with its alarm on rings: the Time's up banner, bent then flat.
        let ringing = try importDuoTimer(app, label: "Duo ring", seconds: 20, alarm: true)
        sleep(24)
        let stop = app.buttons["Stop"].firstMatch
        if stop.waitForExistence(timeout: 5) {
            XCTAssertLessThanOrEqual(stop.frame.maxX, Self.foldStart + 1, "the banner keeps off the fold: \(stop.frame)")
            duoShot("Duo · Time's up · bent")
            hinge.angle = .pi
            sleep(2)
            duoShot("Duo · Time's up · flat")
            stop.tap()
        } else {
            log += "no Time's up banner (AlarmKit may own the alert here)\n"
        }
        removeDuoTimer(app, id: ringing)

        let attachment = XCTAttachment(string: log)
        attachment.name = "Duo hinge log"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Show on Screen on the open Duo (owner's picks A + 2C, 2026-12-21): the time
    /// (Portrait) beside its controls, flat and bent; closed, the cover's Portrait alone.
    @MainActor
    func testDuoRealHingeShowOnScreenStands() throws {
        guard let hinge = XCUIDevice.shared.hinge else { throw XCTSkip("no hinge: only the iPhone Duo has one") }
        continueAfterFailure = true
        hinge.angle = .pi
        defer { hinge.angle = 0 }
        let app = XCUIApplication()
        app.launchArguments = ["-DisplayControlsStay"]
        app.launch()
        let id = try importDuoTimer(app, label: "Duo show", seconds: 900)
        defer { removeDuoTimer(app, id: id) }
        app.open(URL(string: "sharedtimer://timer/" + id)!)
        let share = app.buttons["Share"].firstMatch
        XCTAssertTrue(share.waitForExistence(timeout: 10))
        share.tap()
        if app.alerts.buttons["Skip"].waitForExistence(timeout: 3) { app.alerts.buttons["Skip"].tap() }
        if app.buttons["SendInvite"].waitForExistence(timeout: 8) {
            let other = app.buttons["otherWaysToShare"]
            for _ in 0..<3 where !other.isHittable { app.swipeUp() }
            other.tap()
        }
        let show = app.buttons["ShowOnScreen"]
        XCTAssertTrue(show.waitForExistence(timeout: 10))
        show.tap()
        let start = app.buttons["StartDisplay"]
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        start.tap()

        let pane = app.descendants(matching: .any)["DisplayStandPane"]
        let time = app.descendants(matching: .any)["DisplayLayout-portrait"]
        let pause = app.buttons["DisplayStandPause"]
        let middle = Self.openWidth / 2

        // Flat: the halves meet at the middle.
        XCTAssertTrue(pane.waitForExistence(timeout: 10), "open flat shows the controls half")
        XCTAssertTrue(time.exists, "the time half is the Portrait layout")
        XCTAssertLessThanOrEqual(time.frame.maxX, middle + 1, "time left of the middle: \(time.frame)")
        XCTAssertGreaterThanOrEqual(pause.frame.minX, middle - 1, "Pause right of the middle: \(pause.frame)")
        duoShot("Duo · Show on Screen flat")

        // A tap changes the timer through the Lock Screen card's path.
        pause.tap()
        let resumed = NSPredicate(format: "label CONTAINS %@", "Resume")
        expectation(for: resumed, evaluatedWith: pause)
        waitForExpectations(timeout: 8)
        XCTAssertTrue(app.buttons["+1:00"].exists, "a paused timer keeps +1:00")

        // Bent: each half clear of the fold.
        hinge.angle = .pi / 2
        sleep(2)
        XCTAssertTrue(pane.exists, "bent keeps the controls half")
        XCTAssertLessThanOrEqual(time.frame.maxX, Self.foldStart + 1, "time clear of the fold: \(time.frame)")
        XCTAssertGreaterThanOrEqual(pause.frame.minX, Self.foldEnd - 1, "controls clear of the fold: \(pause.frame)")
        duoShot("Duo · Show on Screen bent")
        pause.tap()
        let paused = NSPredicate(format: "label CONTAINS %@", "Pause")
        expectation(for: paused, evaluatedWith: pause)
        waitForExpectations(timeout: 8)

        // Closed: the cover is today's Portrait, no controls half.
        hinge.angle = 0
        sleep(3)
        XCTAssertTrue(time.waitForExistence(timeout: 5), "closed shows the Portrait layout")
        XCTAssertFalse(pane.exists, "closed has no controls half")
        duoShot("Duo · Show on Screen closed")

        // Open again, then Done closes it.
        hinge.angle = .pi
        sleep(2)
        XCTAssertTrue(pane.waitForExistence(timeout: 5), "open again brings the controls back")
        app.buttons["DisplayDone"].firstMatch.tap()
        XCTAssertTrue(pane.waitForNonExistence(timeout: 5), "Done closes Show on Screen")
        if app.buttons["ShowOnScreenClose"].waitForExistence(timeout: 3) { app.buttons["ShowOnScreenClose"].tap() }
    }

    /// 1.0.18: the typing bar and Ready at on the open Duo. Flat and bent the New panel
    /// (typing bar, Ready at choice) keeps to the list's pane; the plan's sheets and its
    /// row are screenshotted flat, bent and closed; Start Now makes the item's timer.
    @MainActor
    func testDuoRealHingeTypingBarAndReadyAt() throws {
        guard let hinge = XCUIDevice.shared.hinge else { throw XCTSkip("no hinge: only the iPhone Duo has one") }
        continueAfterFailure = true
        defer { hinge.angle = 0 }
        hinge.angle = .pi
        let app = XCUIApplication()
        app.launchArguments = ["-DuoReadout", "YES"]
        app.launch()
        sleep(2)
        XCTAssertTrue(duoReadout(app).hasSuffix("spread"), "open flat splits: " + duoReadout(app))

        for (name, angle, edge) in [("flat", CGFloat.pi, Self.openWidth / 2), ("bent", CGFloat.pi / 2, Self.foldStart)] {
            hinge.angle = angle
            sleep(2)
            duoTab(app, "Mine")
            duoPlus(app).tap()
            duoShot("Duo · New panel opened · " + name)
            let field = app.textFields["quickEntryField"]
            XCTAssertTrue(field.waitForExistence(timeout: 5), "the typing bar is in the panel " + name)
            XCTAssertLessThanOrEqual(field.frame.maxX, edge + 1, "the typing bar stays on the list's pane \(name): \(field.frame)")
            let readyAt = app.buttons["New Ready At"]
            XCTAssertTrue(readyAt.waitForExistence(timeout: 3), "Ready at is offered " + name)
            XCTAssertLessThanOrEqual(readyAt.frame.maxX, edge + 1, "Ready at stays on the list's pane \(name): \(readyAt.frame)")
            field.tap()
            field.typeText("tea 4 min")
            let preview = app.buttons["quickEntryPreview"]
            XCTAssertTrue(preview.waitForExistence(timeout: 5), "the preview shows " + name)
            XCTAssertLessThanOrEqual(preview.frame.maxX, edge + 1, "the preview stays on the list's pane \(name): \(preview.frame)")
            duoShot("Duo · typing bar · " + name)
            // Closed by a relaunch: whether the simulator shows its on-screen keyboard
            // (which covers the rail's ×) varies from run to run.
            app.terminate()
            app.launch()
            sleep(2)
        }

        // Make a plan, flat.
        hinge.angle = .pi
        sleep(2)
        let planName = "Duo plan \(Int.random(in: 1000...9999))"
        let item = "Duo pasta \(Int.random(in: 1000...9999))"
        duoPlus(app).tap()
        app.buttons["New Ready At"].tap()
        let nameField = app.textFields["planName"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 5))
        nameField.tap()
        nameField.typeText(planName)
        let itemField = app.textFields["Name, like Potatoes"]
        for _ in 0..<4 where !(itemField.value(forKey: "hasKeyboardFocus") as? Bool ?? false) {
            itemField.tap()
            sleep(1)
        }
        itemField.typeText(item)
        duoShot("Duo · Ready at A · flat, typing")
        // With the on-screen keyboard up on this short window Start is in the top bar,
        // else at the foot (the simulator doesn't always show the keyboard); Return
        // puts the keyboard away and the big button back.
        XCTAssertTrue(app.buttons["planStart"].exists, "Start is offered while typing")
        itemField.typeText("\n")
        XCTAssertTrue(app.buttons["planStart"].waitForExistence(timeout: 3))
        duoShot("Duo · Ready at A · flat")
        app.buttons["planStart"].tap()
        sleep(2)
        duoShot("Duo · after Start the plan")

        let row = app.descendants(matching: .any)["planRow-\(planName)"]
        XCTAssertTrue(row.waitForExistence(timeout: 8), "the plan's row is on Mine")
        XCTAssertLessThanOrEqual(row.frame.maxX, Self.openWidth / 2 + 1, "the row is in the list's pane: \(row.frame)")
        duoShot("Duo · Ready at row · flat")
        hinge.angle = 0
        sleep(2)
        XCTAssertTrue(row.waitForExistence(timeout: 5), "closed, the row is still there")
        duoShot("Duo · Ready at row · closed")

        hinge.angle = .pi
        sleep(2)
        row.tap()
        let startNow = app.buttons["planStartNow"]
        XCTAssertTrue(startNow.waitForExistence(timeout: 5))
        duoShot("Duo · Ready at B · flat")
        hinge.angle = .pi / 2
        sleep(2)
        XCTAssertTrue(startNow.exists, "bent, the plan screen stays")
        duoShot("Duo · Ready at B · bent")
        hinge.angle = 0
        sleep(2)
        XCTAssertTrue(startNow.exists, "closed, the plan screen stays")
        duoShot("Duo · Ready at B · closed")
        startNow.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label ==[c] %@", "Everything's started")).firstMatch
            .waitForExistence(timeout: 8), "Start Now started the item")

        // Clean up: the plan, then its timer.
        app.buttons["More"].tap()
        app.buttons["Delete Plan"].firstMatch.tap()
        app.buttons.matching(NSPredicate(format: "label == %@", "Delete Plan")).element(boundBy: 0).tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 8))
        let card = duoCard(app, item)
        if card.waitForExistence(timeout: 5) {
            card.tap()
            let delete = app.buttons["Delete"]
            if delete.waitForExistence(timeout: 5) {
                if !delete.isHittable { app.swipeUp() }
                delete.tap()
            }
        }
        app.terminate()
    }

    /// Open, the list's cards run to the edge of their pane, flat and bent. The list's
    /// stack used to take the whole window's trailing safe area (the rail's 84 pt at the
    /// far right), so every card stopped 84 pt short with a dark band before the timer.
    @MainActor
    func testDuoRealHingeListCardsReachThePaneEdge() throws {
        guard let hinge = XCUIDevice.shared.hinge else { throw XCTSkip("no hinge: only the iPhone Duo has one") }
        hinge.angle = .pi
        defer { hinge.angle = .pi }
        sleep(2)
        let app = XCUIApplication()
        app.launch()
        let id = try importDuoTimer(app, label: "Edge probe", seconds: 600)
        defer { removeDuoTimer(app, id: id); app.terminate() }
        for (pose, angle) in [("flat", Double.pi), ("bent", Double.pi * 0.62)] {
            hinge.angle = angle
            sleep(3)
            let card = duoCard(app, "Edge probe")
            XCTAssertTrue(card.waitForExistence(timeout: 10), pose)
            let list = app.collectionViews.firstMatch
            XCTAssertTrue(list.exists, pose)
            let textEnd = card.staticTexts.allElementsBoundByIndex.map(\.frame.maxX).max() ?? 0
            // The digits end inside the card's own padding (16 pt margin + about 20 pt).
            XCTAssertGreaterThan(textEnd, list.frame.maxX - 60,
                                 "\(pose): the card's text ends at \(textEnd), the pane at \(list.frame.maxX)")
            duoShot("list-edge-\(pose)")
        }
    }
}
#endif
