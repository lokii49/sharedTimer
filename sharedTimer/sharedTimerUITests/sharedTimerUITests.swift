//
//  sharedTimerUITests.swift
//  sharedTimerUITests
//
//  Created by Lokesh Pudhari on 09/08/26.
//

import XCTest
import Network
import os

final class sharedTimerUITests: XCTestCase {

    /// A tab: iPhone's system tab bar by its label (iOS drops the items' identifiers on
    /// some launches), iPad's sidebar row by identifier.
    @MainActor
    func tab(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return sidebarRow(app, "tab-\(id)") }
        let label = ["mine": "Mine", "shared": "Shared", "history": "History"][id] ?? id
        return app.tabBars.buttons[label]
    }

    /// An iPad sidebar row by identifier. The iOS 27.3 simulator gives the row's symbol
    /// (an Image, never hittable) the identifier too, and other elements carry it on the
    /// 13-inch: the row's text is the one a tap selects.
    @MainActor
    func sidebarRow(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.staticTexts.matching(identifier: identifier).firstMatch
    }

    /// "+": the system bar's detached circle on iPhone ("New", or "Close" while the panel
    /// is open), the sidebar's + on iPad.
    @MainActor
    func plusButton(_ app: XCUIApplication) -> XCUIElement {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return app.buttons["newButton"].firstMatch }
        return app.tabBars.buttons.matching(NSPredicate(format: "label IN %@", ["New", "Close"])).firstMatch
    }

    /// History: a tab on iPhone (Glass Room), a toolbar button on iPad.
    @MainActor
    func openHistory(_ app: XCUIApplication) -> Bool {
        revealSidebarIfNeeded(app)
        let tab = tab(app, "history")
        guard tab.waitForExistence(timeout: 10) else { return false }
        tab.tap()
        return true
    }

    /// People is a real List: rows below the sheet's edge aren't built until scrolled
    /// to. Drags the list up until `element` is on screen.
    @MainActor @discardableResult
    func scrollPeople(_ app: XCUIApplication, to element: XCUIElement, attempts: Int = 8) -> Bool {
        let list = app.collectionViews["peopleList"]
        for _ in 0..<attempts {
            if element.exists && element.isHittable { return true }
            // Drag inside the part of the list that's on screen: on iPad the half-height
            // sheet runs past the bottom edge, and a drag starting there scrolls nothing.
            let visible = list.frame.intersection(app.windows.firstMatch.frame)
            let origin = app.coordinate(withNormalizedOffset: .zero)
            let from = origin.withOffset(CGVector(dx: visible.midX, dy: visible.minY + visible.height * 0.75))
            from.press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: visible.midX, dy: visible.minY + visible.height * 0.4)))
        }
        return element.exists && element.isHittable
    }

    /// iPad in portrait folds the sidebar (tabs, +, Settings) away behind Show Sidebar.
    @MainActor
    func revealSidebarIfNeeded(_ app: XCUIApplication) {
        let show = app.buttons["Show Sidebar"]
        if !tab(app, "mine").waitForExistence(timeout: 3), show.exists { show.tap() }
    }

    /// E1 (owner's pick B): Share on a timer nobody's on opens the invite card first;
    /// closing it leaves People underneath.
    @MainActor
    func closeFirstInvite(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let send = app.buttons["SendInvite"]
        XCTAssertTrue(send.waitForExistence(timeout: 10), "the first Share opens the invite card", file: file, line: line)
        let other = app.buttons["otherWaysToShare"]
        for _ in 0..<3 where !other.isHittable { app.swipeUp() }
        other.tap()
        XCTAssertTrue(send.waitForNonExistence(timeout: 5), file: file, line: line)
    }

    /// Back to the list: the Mine tab (iPhone tab bar, iPad sidebar).
    @MainActor
    func closeHistory(_ app: XCUIApplication) {
        revealSidebarIfNeeded(app)
        tab(app, "mine").tap()
    }
    private var widgetTestURL: URL?


    override func setUpWithError() throws {
        // Put setup code here. This method is called before the invocation of each test method in the class.

        // In UI tests it is usually best to stop immediately when a failure occurs.
        continueAfterFailure = false
        // A test that turned the device and then failed hard (no `defer` runs) must not
        // leave the next one in landscape.
        XCUIDevice.shared.orientation = .portrait

        // In UI tests it’s important to set the initial state - such as interface orientation - required for your tests before they run. The setUp method is a good place to do this.
    }

    override func tearDownWithError() throws {
        if let url = widgetTestURL {
            let app = XCUIApplication()
            app.open(url)
            let delete = app.buttons["Delete"]
            if delete.waitForExistence(timeout: 3) { delete.tap() }
            app.terminate()
        }
        widgetTestURL = nil
    }

    @MainActor
    func testExample() throws {
        // UI tests must launch the application that they test.
        let app = XCUIApplication()
        app.launch()

        // Use XCTAssert and related functions to verify your tests produce the correct results.
        // XCUIAutomation Documentation
        // https://developer.apple.com/documentation/xcuiautomation
    }

    @MainActor
    func testShareLinkPresentsSystemShareSheet() throws {
        // The system share sheet must show up on top of ShareTimerSheet.
        let app = XCUIApplication()
        let id = UUID().uuidString
        var share = URLComponents(string: "https://mirrornotes.org/timer")!
        share.queryItems = [
            URLQueryItem(name: "id", value: id),
            URLQueryItem(name: "label", value: "Share Sheet Test"),
            URLQueryItem(name: "end", value: String(Date().addingTimeInterval(300).timeIntervalSince1970)),
            URLQueryItem(name: "dur", value: "300"),
            URLQueryItem(name: "kind", value: "timer"),
            URLQueryItem(name: "alarm", value: "0"),
            URLQueryItem(name: "vib", value: "0")
        ]
        let link = try XCTUnwrap(URL(string: "sharedtimer://timer/" + id))
        widgetTestURL = link
        app.open(try XCTUnwrap(share.url))
        let addButton = app.buttons["Add to My Timers"]
        XCTAssertTrue(addButton.waitForExistence(timeout: 10))
        addButton.tap()
        if app.alerts.buttons["Not Now"].exists { app.alerts.buttons["Not Now"].tap() }
        let row = app.staticTexts["Share Sheet Test"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.press(forDuration: 1.0)
        let shareButton = app.buttons["Share…"]
        XCTAssertTrue(shareButton.waitForExistence(timeout: 10))
        shareButton.tap()
        // First share asks for a display name unless one is already stored.
        let skipName = app.alerts.buttons["Skip"]
        if skipName.waitForExistence(timeout: 3) { skipName.tap() }
        closeFirstInvite(app)
        // Not shared yet: People, with Copy in its Copy / QR / Screen row (G9).
        let shareLink = app.buttons["SendCopy"]
        XCTAssertTrue(shareLink.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["QRCodeButton"].exists)
        XCTAssertTrue(app.buttons["ShowOnScreen"].exists)
        // The QR (1.0.18: dots + the hourglass) shows as one labelled image.
        app.buttons["QRCodeButton"].tap()
        let code = app.images["QR code for Share Sheet Test"]
        XCTAssertTrue(code.waitForExistence(timeout: 5))
        let qrShot = XCTAttachment(screenshot: app.screenshot())
        qrShot.name = "People · QR code"
        qrShot.lifetime = .keepAlways
        add(qrShot)
        app.buttons["QRCodeButton"].tap()
        XCTAssertTrue(code.waitForNonExistence(timeout: 5))
        shareLink.tap()
        // The system sheet's Copy action, not our own row's "Copy" label (People is a
        // collection view too; on iPad the share popover covers it).
        let copy = app.collectionViews.matching(NSPredicate(format: "identifier != 'peopleList'")).staticTexts["Copy"].firstMatch
        // Apple's share sheet can take a while to fill in; 10s failed now and then.
        XCTAssertTrue(copy.waitForExistence(timeout: 30))
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "System share sheet over ShareTimerSheet"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        copy.tap()
        XCTAssertTrue(shareLink.waitForExistence(timeout: 5))
        app.buttons["Done"].tap()
    }

    @MainActor
    func testRightToLeftLayoutScreenshots() throws {
        // Visual check for the Arabic (RTL) localization: list, Settings, a timer's detail.
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(ar)", "-AppleLocale", "ar_SA"]
        let id = UUID().uuidString
        var share = URLComponents(string: "https://mirrornotes.org/timer")!
        share.queryItems = [
            URLQueryItem(name: "id", value: id),
            URLQueryItem(name: "label", value: "RTL"),
            URLQueryItem(name: "end", value: String(Date().addingTimeInterval(300).timeIntervalSince1970)),
            URLQueryItem(name: "dur", value: "300"),
            URLQueryItem(name: "kind", value: "timer"),
            URLQueryItem(name: "alarm", value: "0"),
            URLQueryItem(name: "vib", value: "0")
        ]
        widgetTestURL = try XCTUnwrap(URL(string: "sharedtimer://timer/" + id))
        app.launch()
        app.open(try XCTUnwrap(share.url))
        sleep(3)
        attachScreenshot(app, "RTL add sheet")
        let add = app.buttons["إضافة إلى مؤقتاتي"]  // "Add to My Timers" in Arabic
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        add.tap()
        sleep(2)
        attachScreenshot(app, "RTL list")
        let settings = app.buttons["settingsButton"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        sleep(2)
        attachScreenshot(app, "RTL Settings")
    }

    private func attachScreenshot(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Tapping a list card opens its detail on iPhone (the iPad split view's tap
    /// selection must not take the tap from the row's NavigationLink).
    @MainActor
    func testTappingACardOpensItsDetail() throws {
        let app = XCUIApplication()
        let id = UUID().uuidString
        let label = "Tap UI \(id.prefix(4))"
        var share = URLComponents(string: "https://lokii49.github.io/sharedTimer/t.html")!
        share.queryItems = [
            URLQueryItem(name: "id", value: id), URLQueryItem(name: "label", value: label),
            URLQueryItem(name: "end", value: String(Date().addingTimeInterval(3600).timeIntervalSince1970)),
            URLQueryItem(name: "dur", value: "3600"), URLQueryItem(name: "kind", value: "timer"),
            URLQueryItem(name: "alarm", value: "0"), URLQueryItem(name: "vib", value: "0")
        ]
        widgetTestURL = try XCTUnwrap(URL(string: "sharedtimer://timer/" + id))
        app.open(try XCTUnwrap(share.url))
        let addButton = app.buttons["Add to My Timers"]
        XCTAssertTrue(addButton.waitForExistence(timeout: 10))
        addButton.tap()
        if app.alerts.buttons["Not Now"].exists { app.alerts.buttons["Not Now"].tap() }
        let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        card.tap()
        XCTAssertTrue(app.buttons["Pause"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Delete"].exists)
    }

    /// A quiet timer (no alarm, no vibration) never shows Stop, so its orange overtime
    /// count had no way to end before its hour. "Done" beside Repeat ends it (owner's
    /// pick A, 2026-11-28).
    @MainActor
    func testDoneEndsAQuietTimersOvertimeCount() throws {
        let app = XCUIApplication()
        let id = UUID().uuidString
        let label = "Done UI \(id.prefix(4))"
        var share = URLComponents(string: "https://lokii49.github.io/sharedTimer/t.html")!
        share.queryItems = [
            URLQueryItem(name: "id", value: id), URLQueryItem(name: "label", value: label),
            URLQueryItem(name: "end", value: String(Date().addingTimeInterval(-30).timeIntervalSince1970)),
            URLQueryItem(name: "dur", value: "120"), URLQueryItem(name: "kind", value: "timer"),
            URLQueryItem(name: "alarm", value: "0"), URLQueryItem(name: "vib", value: "0")
        ]
        widgetTestURL = try XCTUnwrap(URL(string: "sharedtimer://timer/" + id))
        app.open(try XCTUnwrap(share.url))
        let addButton = app.buttons["Add to My Timers"]
        XCTAssertTrue(addButton.waitForExistence(timeout: 10))
        addButton.tap()
        if app.alerts.buttons["Not Now"].exists { app.alerts.buttons["Not Now"].tap() }
        let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        card.tap()

        let overtime = app.staticTexts.matching(NSPredicate(format: "label ENDSWITH ' over'")).firstMatch
        XCTAssertTrue(overtime.waitForExistence(timeout: 10), "a finished quiet timer counts overtime")
        let done = app.buttons["Done"]
        XCTAssertTrue(done.exists)
        XCTAssertTrue(app.buttons["Repeat"].exists)
        XCTAssertFalse(app.buttons["Stop"].exists, "nothing rings for a quiet timer")
        let before = XCTAttachment(screenshot: app.screenshot())
        before.name = "Overtime with Done"
        before.lifetime = .keepAlways
        add(before)

        done.tap()
        // Gone straight away, not on the next tick.
        let gone = NSPredicate(format: "exists == false")
        wait(for: [expectation(for: gone, evaluatedWith: done), expectation(for: gone, evaluatedWith: overtime)], timeout: 2)
        XCTAssertTrue(app.buttons["Repeat"].exists)
        let after = XCTAttachment(screenshot: app.screenshot())
        after.name = "After Done"
        after.lifetime = .keepAlways
        add(after)

        // Don't leave the fixture in the device's real History. (iPad: the list stays
        // beside the detail, so there's no back step.)
        if UIDevice.current.userInterfaceIdiom != .pad { app.navigationBars.buttons.element(boundBy: 0).tap() }
        guard openHistory(app) else { return }
        let row = app.staticTexts[label].firstMatch
        if row.waitForExistence(timeout: 5) {
            row.swipeLeft()
            let forget = app.buttons["Forget"].firstMatch
            if forget.waitForExistence(timeout: 3) { forget.tap() }
        }
        closeHistory(app)
    }

    /// Glass Room stage 2: the Shared tab, from what's stored on the phone only (seeded:
    /// the simulator has no iCloud account). A timer this person shares, with People's
    /// summary and someone asking; one shared with them, with its owner and the last
    /// change someone else made. Back from a timer opened here returns to Shared.
    @MainActor
    func testSharedTabShowsWhoIsOnEachTimer() throws {
        #if targetEnvironment(simulator)
        let app = XCUIApplication()
        let tag = UUID().uuidString.prefix(4)
        let ownID = UUID().uuidString, joinedID = UUID().uuidString
        let ownLabel = "Shared Own \(tag)", joinedLabel = "Shared With \(tag)"
        let stamp = String(Int(Date().timeIntervalSince1970) - 120)
        func link(_ id: String, _ label: String, upd: String?) throws -> URL {
            var share = URLComponents(string: "https://mirrornotes.org/timer")!
            share.queryItems = [
                URLQueryItem(name: "id", value: id), URLQueryItem(name: "label", value: label),
                URLQueryItem(name: "end", value: String(Date().addingTimeInterval(3600).timeIntervalSince1970)),
                URLQueryItem(name: "dur", value: "3600"), URLQueryItem(name: "kind", value: "timer"),
                URLQueryItem(name: "alarm", value: "0"), URLQueryItem(name: "vib", value: "0")
            ] + (upd.map { [URLQueryItem(name: "upd", value: $0)] } ?? [])
            return try XCTUnwrap(share.url)
        }
        // Clean up both even when an assertion fails, from their own screens. The screen's
        // own button is labelled "Delete for Everyone" too: confirm with the dialog's.
        addTeardownBlock { @MainActor in
            for (id, label) in [(joinedID, joinedLabel), (ownID, ownLabel)] {
                app.open(URL(string: "sharedtimer://timer/" + id)!)
                let delete = app.buttons["Delete"]
                guard delete.waitForExistence(timeout: 8) else { continue }
                delete.tap()
                let confirm = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier != %@", "Delete for Everyone", "Delete")).firstMatch
                if confirm.waitForExistence(timeout: 2) { confirm.tap() }
                let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
                _ = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: card)], timeout: 20)
            }
        }
        app.launch()
        for (id, label, upd) in [(ownID, ownLabel, nil), (joinedID, joinedLabel, stamp)] {
            app.open(try link(id, label, upd: upd))
            let addButton = app.buttons["Add to My Timers"]
            XCTAssertTrue(addButton.waitForExistence(timeout: 10))
            addButton.tap()
            if app.alerts.buttons["Not Now"].waitForExistence(timeout: 2) { app.alerts.buttons["Not Now"].tap() }
        }
        // G4, while nothing is shared: How invites work, then Share a Timer → pick → People.
        revealSidebarIfNeeded(app)
        let emptyShared = tab(app, "shared")
        XCTAssertTrue(emptyShared.waitForExistence(timeout: 10))
        emptyShared.tap()
        let shareATimer = app.buttons["shareATimer"]
        // Only on an empty Shared tab: shared timers another test left behind (finished
        // ones stay a day) fill it, and those aren't this test's to delete.
        if shareATimer.waitForExistence(timeout: 5) {
        app.buttons["How invites work"].tap()
        XCTAssertTrue(app.navigationBars["How invites work"].waitForExistence(timeout: 5))
        app.navigationBars["How invites work"].buttons["Done"].tap()
        XCTAssertTrue(shareATimer.waitForExistence(timeout: 5))
        shareATimer.tap()
        let pick = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", ownLabel)).firstMatch
        XCTAssertTrue(pick.waitForExistence(timeout: 5))
        pick.tap()
        // A fresh install asks for a name at the first share.
        if app.alerts.buttons["Skip"].waitForExistence(timeout: 3) { app.alerts.buttons["Skip"].tap() }
        closeFirstInvite(app)
        // People for that timer (the simulator has no iCloud, so it offers a copy). Its
        // rows are built as they scroll in.
        XCTAssertTrue(app.collectionViews["peopleList"].waitForExistence(timeout: 15))
        XCTAssertTrue(scrollPeople(app, to: app.buttons["SendCopy"]))
        app.buttons["Done"].firstMatch.tap()
        } else {
            XCTContext.runActivity(named: "Shared tab not empty: Share a Timer flow not checked") { _ in }
        }
        app.terminate()
        app.launchArguments = ["-SeedPeople", ownID, "people", "-SeedJoined", joinedID,
                               "-SeedLastChange", joinedID, stamp, "Maya", "extended"]
        app.launch()
        revealSidebarIfNeeded(app)
        let sharedTab = tab(app, "shared")
        XCTAssertTrue(sharedTab.waitForExistence(timeout: 10))
        sharedTab.tap()
        func text(_ format: String, _ value: String) -> XCUIElement {
            app.staticTexts.matching(NSPredicate(format: format, value)).firstMatch
        }
        XCTAssertTrue(text("label ==[c] %@", "You share").waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", ownLabel)).firstMatch.exists)
        // Lee was let in: joined, not an invite waiting (deeper audit O7).
        XCTAssertTrue(text("label == %@", "3 joined · 1 invite not opened").exists)
        XCTAssertTrue(text("label == %@", "Rita asks to join").exists)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Shared tab"; shot.lifetime = .keepAlways; add(shot)

        // Review opens People for that timer.
        app.buttons["reviewRequest-" + ownID].tap()
        XCTAssertTrue(app.staticTexts["Jordan (you)"].waitForExistence(timeout: 10))
        app.buttons["Done"].tap()

        // Shared with you sits under every timer you share: shared timers other tests
        // left behind (finished ones stay a day) can push it below the fold.
        let joinedCard = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", joinedLabel)).firstMatch
        let listX = text("label ==[c] %@", "You share").frame.midX  // the list's column (iPad: not the middle)
        let origin = app.coordinate(withNormalizedOffset: .zero), height = app.frame.height
        for _ in 0..<5 where !(joinedCard.exists && joinedCard.isHittable) {
            origin.withOffset(CGVector(dx: listX, dy: height * 0.75))
                .press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: listX, dy: height * 0.35)))
            sleep(1)
        }
        XCTAssertTrue(text("label ==[c] %@", "Shared with you").exists)
        XCTAssertTrue(text("label BEGINSWITH %@", "From Sam · Maya extended · ").exists)
        // The card speaks as one element; its rights badge is in the value.
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "Can change", "Can change")).firstMatch.exists)

        // A timer opened here: no tab bar on its screen, Back returns to Shared.
        XCTAssertTrue(joinedCard.waitForExistence(timeout: 5))
        joinedCard.tap()
        XCTAssertTrue(app.buttons["Delete"].waitForExistence(timeout: 5))
        // iPad at ContentView.wideSplitWidth and up keeps its sidebar beside the detail.
        if UIDevice.current.userInterfaceIdiom == .phone || XCUIScreen.main.screenshot().image.size.width < 1000 {
            XCTAssertFalse(sharedTab.exists)
        }
        // The people line is a button (owner's pick A, 2026-12-20). Shared with you: Apple's
        // sharing screen, which needs iCloud; the simulator has none, so it says so.
        let pill = app.buttons["peoplePill"]
        XCTAssertTrue(pill.waitForExistence(timeout: 5))
        XCTAssertTrue(pill.label.hasPrefix("Shared by Sam"), pill.label)
        pill.tap()
        XCTAssertTrue(app.alerts["Couldn't reach iCloud"].waitForExistence(timeout: 20))
        app.alerts.buttons["OK"].tap()
        // iPad shows the list beside the detail; its first bar button there is Show
        // Sidebar, whose overlay then took the next tap.
        let phone = UIDevice.current.userInterfaceIdiom == .phone
        if phone { app.navigationBars.buttons.element(boundBy: 0).tap() }
        XCTAssertTrue(text("label ==[c] %@", "Shared with you").waitForExistence(timeout: 5))
        // iPad's sidebar is closed after a pick (testIPadOpenKeepsHistorySelected checks its tab).
        if phone { XCTAssertTrue(sharedTab.isSelected) }
        // Your own: the line leads with who's asking, and opens People.
        let ownCard = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", ownLabel)).firstMatch
        for _ in 0..<5 where !(ownCard.exists && ownCard.isHittable) {  // back up past the scroll above
            origin.withOffset(CGVector(dx: listX, dy: height * 0.35))
                .press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: listX, dy: height * 0.75)))
            sleep(1)
        }
        ownCard.tap()
        // On iPad the detail column swaps in place: wait for this timer's line, not any.
        let ownPill = app.buttons.matching(NSPredicate(format: "identifier == 'peoplePill' AND label BEGINSWITH 'Rita asks to join'")).firstMatch
        XCTAssertTrue(ownPill.waitForExistence(timeout: 5), pill.label)
        let line = XCTAttachment(screenshot: app.screenshot()); line.name = "People line"; line.lifetime = .keepAlways; add(line)
        pill.tap()
        XCTAssertTrue(app.collectionViews["peopleList"].waitForExistence(timeout: 15))
        app.buttons["Done"].firstMatch.tap()
        if phone { app.navigationBars.buttons.element(boundBy: 0).tap() }
        #endif
    }

    /// iPad's + menu: From Calendar opens New Countdown straight into Import from
    /// Calendar, in both layouts (list + detail in portrait, three columns in
    /// landscape). The flag used to reach the sheet stale there, and the import never
    /// opened.
    @MainActor
    func testIPadFromCalendarOpensTheImport() throws {
        #if targetEnvironment(simulator)
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("iPhone: testPlusMenuOffersEveryNewThing") }
        let app = XCUIApplication()
        app.launch()
        defer { XCUIDevice.shared.orientation = .portrait }
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
            XCUIDevice.shared.orientation = orientation
            let new = app.buttons["New"]
            XCTAssertTrue(new.waitForExistence(timeout: 10))
            new.tap()
            let item = app.buttons["From Calendar"]
            XCTAssertTrue(item.waitForExistence(timeout: 5))
            // A tap while the menu is still opening is lost (seen in a full iPad run).
            _ = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: item)], timeout: 3)
            item.tap()
            if item.waitForExistence(timeout: 1.5), item.isHittable { item.tap() }
            // The import asks for Calendar access on its first opening: either way it opened.
            let importBar = app.navigationBars["Import from Calendar"]
            let prompt = system.buttons["Allow Full Access"].firstMatch
            let opened = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in importBar.exists || prompt.exists }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [opened], timeout: 10), .completed, "\(orientation.rawValue)")
            if prompt.exists { prompt.tap() }
            XCTAssertTrue(importBar.waitForExistence(timeout: 10))
            importBar.buttons["Cancel"].tap()
            let cancel = app.buttons["Cancel"].firstMatch
            XCTAssertTrue(cancel.waitForExistence(timeout: 5))
            cancel.tap()
            XCTAssertTrue(new.waitForExistence(timeout: 5))
        }
        #endif
    }

    /// iPhone uses the system tab bar (owner, 2026-12-18): hold a tab and slide to
    /// another, as in Apple's apps; "+" sits in the detached circle and never becomes
    /// the selected tab.
    @MainActor
    func testSystemTabBarSlidesBetweenTabsAndPlusKeepsTheTab() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("iPhone's tab bar") }
        let app = XCUIApplication()
        app.launch()
        let mine = tab(app, "mine"), history = tab(app, "history"), plus = plusButton(app)
        XCTAssertTrue(mine.waitForExistence(timeout: 10))
        XCTAssertTrue(app.tabBars.firstMatch.exists, "the system bar is showing")
        mine.press(forDuration: 0.4, thenDragTo: history)
        XCTAssertTrue(history.waitForSelected(timeout: 3), "sliding to History selects it")
        plus.tap()
        XCTAssertTrue(app.buttons["New Timer"].waitForExistence(timeout: 3))
        XCTAssertTrue(history.isSelected, "+ left the selected tab alone")
        XCTAssertTrue(plus.isHittable, "× stays in reach above the dim")
        plus.tap()
        XCTAssertTrue(app.buttons["New Timer"].waitForNonExistence(timeout: 3))
        history.press(forDuration: 0.4, thenDragTo: mine)
        XCTAssertTrue(mine.waitForSelected(timeout: 3), "sliding back to Mine selects it")
    }

    /// The system tab bar comes back after a detail screen closes, however it closes
    /// (owner, 2026-12-18: on the 14 Pro the bar was gone "after a while").
    @MainActor
    func testTabBarComesBackAfterADetailCloses() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("iPhone's tab bar") }
        let app = XCUIApplication()
        let id = UUID().uuidString
        let label = "Bar back \(id.prefix(4))"
        var share = URLComponents(string: "https://mirrornotes.org/timer")!
        share.queryItems = [
            URLQueryItem(name: "id", value: id), URLQueryItem(name: "label", value: label),
            URLQueryItem(name: "end", value: String(Date().addingTimeInterval(900).timeIntervalSince1970)),
            URLQueryItem(name: "dur", value: "900"), URLQueryItem(name: "kind", value: "timer"),
            URLQueryItem(name: "alarm", value: "0"), URLQueryItem(name: "vib", value: "0")
        ]
        widgetTestURL = try XCTUnwrap(URL(string: "sharedtimer://timer/" + id))
        app.open(try XCTUnwrap(share.url))
        let addButton = app.buttons["Add to My Timers"]
        XCTAssertTrue(addButton.waitForExistence(timeout: 10))
        addButton.tap()
        if app.alerts.buttons["Not Now"].waitForExistence(timeout: 2) { app.alerts.buttons["Not Now"].tap() }
        XCTAssertTrue(addButton.waitForNonExistence(timeout: 5))
        let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
        let mine = tab(app, "mine")
        func open() {
            XCTAssertTrue(card.waitForExistence(timeout: 5))
            card.tap()
            XCTAssertTrue(app.buttons["Delete"].waitForExistence(timeout: 5), "the detail opened")
            XCTAssertTrue(tab(app, "history").waitForNonExistence(timeout: 3), "no tab bar on a detail (G7)")
            sleep(1)
        }
        func barIsBack(_ how: String) {
            XCTAssertTrue(mine.waitForExistence(timeout: 5) && mine.isHittable, "the tab bar came back after \(how)")
            let a = XCTAttachment(screenshot: app.screenshot()); a.name = "After \(how)"; a.lifetime = .keepAlways; add(a)
        }
        open()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        barIsBack("Back")
        open()
        let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
        top.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)))
        barIsBack("a swipe down")
        open()
        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
        edge.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)))
        barIsBack("an edge swipe")
        // A while later, with the list ticking.
        sleep(5)
        barIsBack("waiting")
        // A widget or Live Activity link while History is in front, then Back.
        let link = try XCTUnwrap(widgetTestURL)
        XCTAssertTrue(openHistory(app))
        XCUIDevice.shared.system.open(link)
        XCTAssertTrue(app.buttons["Delete"].waitForExistence(timeout: 5))
        sleep(1)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        barIsBack("a link from History")
        // A link replacing an open detail screen, then a swipe down.
        open()
        XCUIDevice.shared.system.open(link)
        sleep(2)
        top.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)))
        barIsBack("a link over the detail, then a swipe down")
        // Into the app from the background.
        XCUIDevice.shared.press(.home)
        sleep(2)
        app.activate()
        barIsBack("coming back from the Home Screen")
    }

    /// The owner's path: a timer made from "+", opened, paused, left by slow and
    /// cancelled swipes, deleting from its screen, and the stopwatch.
    @MainActor
    func testTabBarComesBackOnTheNewTimerPath() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("iPhone's tab bar") }
        let app = XCUIApplication()
        app.launch()
        let mine = tab(app, "mine")
        XCTAssertTrue(mine.waitForExistence(timeout: 10))
        func barIsBack(_ how: String) {
            let ok = mine.waitForExistence(timeout: 5) && mine.isHittable
            let a = XCTAttachment(screenshot: app.screenshot()); a.name = "After \(how)"; a.lifetime = .keepAlways; add(a)
            XCTAssertTrue(ok, "the tab bar came back after \(how)")
        }
        // Made from "+" → New Timer, with a unique name.
        let label = "Owner path \(UUID().uuidString.prefix(4))"
        plusButton(app).tap()
        XCTAssertTrue(app.buttons["New Timer"].waitForExistence(timeout: 3))
        app.buttons["New Timer"].tap()
        let name = app.textFields.firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap(); name.typeText(label)
        app.buttons["Start"].tap()
        let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
        if app.buttons["Delete"].waitForExistence(timeout: 2) {
            app.navigationBars.buttons.element(boundBy: 0).tap()  // if Start opened it
        }
        barIsBack("starting from +")
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.tap()
        XCTAssertTrue(app.buttons["Delete"].waitForExistence(timeout: 5))
        if app.buttons["Pause"].waitForExistence(timeout: 2) { app.buttons["Pause"].tap() }
        sleep(1)
        // A slow edge swipe let go halfway: cancelled, the detail stays.
        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
        edge.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)),
                   withVelocity: .slow, thenHoldForDuration: 0.3)
        sleep(1)
        if app.buttons["Delete"].exists {
            // A slow swipe down, all the way.
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
                .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)),
                       withVelocity: .slow, thenHoldForDuration: 0)
        }
        sleep(1)
        if app.buttons["Delete"].exists { app.navigationBars.buttons.element(boundBy: 0).tap() }
        barIsBack("a cancelled then slow swipe")
        sleep(5)
        barIsBack("waiting with a paused timer")
        // Delete it from its screen: the list comes back with the bar.
        card.tap()
        XCTAssertTrue(app.buttons["Delete"].waitForExistence(timeout: 5))
        app.buttons["Delete"].tap()
        if app.alerts.buttons["Delete"].waitForExistence(timeout: 2) { app.alerts.buttons["Delete"].tap() }
        barIsBack("deleting from the timer's screen")
        // Days Since and Stopwatch screens.
        plusButton(app).tap()
        XCTAssertTrue(app.buttons["Stopwatch"].waitForExistence(timeout: 3))
        app.buttons["Stopwatch"].tap()
        sleep(2)
        let done = app.buttons.matching(NSPredicate(format: "label IN %@", ["Done", "Close"])).firstMatch
        if done.waitForExistence(timeout: 3) { done.tap() }
        barIsBack("the stopwatch")
    }

    /// Settings in English, Arabic and at the largest text size (screenshots, top and
    /// bottom of each).
    @MainActor
    func testSettingsLooks() throws {
        for (name, args) in [("default", [String]()),
                             ("Arabic", ["-AppleLanguages", "(ar)", "-AppleLocale", "ar_SA"]),
                             ("largest text", ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])] {
            let app = XCUIApplication()
            app.launchArguments = args
            app.launch()
            let settings = app.buttons["settingsButton"]
            XCTAssertTrue(settings.waitForExistence(timeout: 10), name)
            settings.tap()
            XCTAssertTrue(app.textFields["nameRow"].waitForExistence(timeout: 5), name)
            sleep(1)
            let top = XCTAttachment(screenshot: app.screenshot()); top.name = "Settings \(name)"; top.lifetime = .keepAlways; add(top)
            for _ in 0..<6 { app.swipeUp() }
            let bottom = XCTAttachment(screenshot: app.screenshot()); bottom.name = "Settings \(name), bottom"; bottom.lifetime = .keepAlways; add(bottom)
            app.terminate()
        }
    }

    /// G13 on iPad, landscape: the system sidebar and its + menu (screenshots).
    @MainActor
    func testIPadSidebarLooks() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("iPad only") }
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = XCUIApplication()
        app.launch()
        let mine = tab(app, "mine")
        XCTAssertTrue(mine.waitForExistence(timeout: 10))
        sleep(1)
        func shot(_ name: String) {
            // app.screenshot() captures landscape wrongly on iOS 27.2 (see Show on Screen).
            let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
        }
        shot("iPad sidebar")
        XCTAssertTrue(app.buttons["settingsButton"].exists)
        plusButton(app).tap()
        XCTAssertTrue(app.buttons["New Celebration"].waitForExistence(timeout: 3))
        for item in ["New Timer", "New Countdown", "New Sequence", "Days Since…", "Stopwatch", "From Calendar"] {
            XCTAssertTrue(app.buttons[item].exists, item)
        }
        shot("iPad + menu")
        app.buttons["New Celebration"].tap()
        sleep(2)
        shot("iPad New Celebration")
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["New Celebration"].waitForNonExistence(timeout: 3), "the sheet closed")
        sleep(1)
        tab(app, "history").tap()
        XCTAssertTrue(tab(app, "history").waitForSelected(timeout: 3), "the sidebar selects History")
        sleep(1)
        shot("iPad History")
        tab(app, "shared").tap()
        XCTAssertTrue(tab(app, "shared").waitForSelected(timeout: 3), "the sidebar selects Shared")
        shot("iPad Shared")
    }

    /// E3 (owner's pick C): a request to join this phone is waiting on is a row in Shared,
    /// with Stop Waiting (the seeded share link never resolves, so the retry stays quiet).
    @MainActor
    func testWaitingRequestShowsInShared() throws {
        let app = XCUIApplication()
        let id = "waiting-seed-" + UUID().uuidString
        app.launchArguments = ["-SeedWaiting", id, "Waiting Pasta", "Sam"]
        app.launch()
        revealSidebarIfNeeded(app)
        let shared = tab(app, "shared")
        XCTAssertTrue(shared.waitForExistence(timeout: 10))
        shared.tap()
        let row = app.descendants(matching: .any).matching(identifier: "waiting-\(id)").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        // Section titles are drawn upper case.
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label ==[c] %@", "Asked to join")).firstMatch.exists)
        XCTAssertTrue(app.staticTexts["Waiting for Sam · Waiting Pasta"].exists)
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = "Shared, waiting to join"; a.lifetime = .keepAlways; add(a)
        app.buttons["stopWaiting-\(id)"].tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 5), "Stop Waiting removes the row")
        // And it stays gone after a relaunch (the request is forgotten on this phone).
        app.terminate()
        app.launchArguments = []
        app.launch()
        revealSidebarIfNeeded(app)
        XCTAssertTrue(tab(app, "shared").waitForExistence(timeout: 10))
        tab(app, "shared").tap()
        XCTAssertFalse(row.waitForExistence(timeout: 3))
    }

    /// Device only, two phones (picks 1A and C, 2026-12-20): the other phone made a
    /// view-only invite (TwoDeviceClashTests `nn-invite`) and its link arrives here as
    /// NN_URL (`TEST_RUNNER_NN_URL`). NN_ANSWER=notnow (default) checks the joined offer
    /// says it's an invite, can't be swiped away, and Not Now takes it away; =add adds it
    /// and finds it in Shared. Skipped without NN_URL.
    @MainActor
    func testDeviceNotNowOnAJoinedInvite() throws {
        let env = ProcessInfo.processInfo.environment
        guard let raw = env["NN_URL"], let parsed = URLComponents(string: raw) else { throw XCTSkip("NN_URL not set") }
        // Through the app's own scheme: `from(url:)` ignores host and path.
        var own = URLComponents(string: "sharedtimer://share")!
        own.queryItems = parsed.queryItems
        let link = try XCTUnwrap(own.url)
        print("NN raw=\(raw)\nNN link=\(link.absoluteString)")
        let label = parsed.queryItems?.first(where: { $0.name == "label" })?.value ?? "Not Now test"
        let app = XCUIApplication()
        if env["NN_COLD"] == "1" {
            // The real path for someone tapping an invite: the link launches the app, so
            // the launch pull overlaps the accept.
            app.terminate()
            XCUIDevice.shared.system.open(link)
        } else {
            app.launch()
            XCTAssertTrue(tab(app, "mine").waitForExistence(timeout: 15))
            XCUIDevice.shared.system.open(link)
        }
        let addButton = app.buttons["Add to My Timers"]
        XCTAssertTrue(addButton.waitForExistence(timeout: 15), "the Add sheet")
        // The accept joins, then the sheet says it's an invite.
        let headline = app.staticTexts.matching(NSPredicate(format: "label ENDSWITH %@ OR label == %@", "invited you", "You're invited to a shared timer")).firstMatch
        XCTAssertTrue(headline.waitForExistence(timeout: 30), "the invite headline")
        print("NN headline named=\(headline.label.hasSuffix("invited you"))")
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "inviteRights").firstMatch.exists, "the rights pill")
        print("NN rights=\(app.descendants(matching: .any).matching(identifier: "inviteRights").firstMatch.label)")
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = "Invite offer"; a.lifetime = .keepAlways; add(a)
        // NN_RETAP=1: the same link tapped again while its offer shows (audit 2026-12-20:
        // that wiped the join mark, so a swipe or Not Now only hid a joined share).
        if env["NN_RETAP"] == "1" {
            XCUIDevice.shared.system.open(link)
            sleep(8)
            XCTAssertTrue(addButton.exists, "the re-tap closed the offer")
            print("NN retap kept sheet=\(addButton.exists)")
        }
        // NN_HOLD seconds with the offer up (pulls, the owner's pushes land meanwhile);
        // NN_HOME=1 sends the app home and back halfway (a foreground pull).
        let hold = Int(env["NN_HOLD"] ?? "0") ?? 0
        for second in 0..<hold {
            sleep(1)
            if env["NN_HOME"] == "1", second == hold / 2 {
                XCUIDevice.shared.press(.home)
                sleep(3)
                app.activate()
            }
            if !addButton.exists { XCTFail("the offer closed by itself after \(second + 1) s"); break }
        }
        print("NN hold=\(hold) kept sheet=\(addButton.exists)")
        // Pick C: a swipe down doesn't close it (NN_NOSWIPE=1: an offer of a share this
        // Apple ID is already on, which a swipe may close).
        if env["NN_NOSWIPE"] != "1" {
        let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
        top.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)))
        sleep(2)
        XCTAssertTrue(addButton.exists, "a swipe closed a joined offer")
        print("NN swipe kept sheet=\(addButton.exists)")
        }
        if env["NN_ANSWER"] == "remove" {
            // Never answered, then removed outside the sheet (audit 2026-12-20: it came
            // back at the next foreground). The tour holds the re-offer off at launch;
            // the owner's change (run beside this) has the pull store the timer.
            app.terminate()
            app.launchArguments = ["-ShowWhatsNew"]
            app.launch()
            let next = app.buttons["whatsNewNext"]
            XCTAssertTrue(next.waitForExistence(timeout: 15), "the tour")
            while next.exists { next.tap(); sleep(1) }
            app.launchArguments = []
            XCTAssertFalse(addButton.waitForExistence(timeout: 4), "offered over the tour's close")
            let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
            if !row.waitForExistence(timeout: 20) { tab(app, "shared").tap() }
            XCTAssertTrue(row.waitForExistence(timeout: 20), "the pull stored the timer")
            guard row.exists else { return }
            row.press(forDuration: 1.5)
            let remove = app.buttons["Remove from My Timers"]
            XCTAssertTrue(remove.waitForExistence(timeout: 5), "Remove from My Timers")
            remove.tap()
            sleep(8)  // past the Undo window
            XCUIDevice.shared.press(.home)
            sleep(3)
            app.activate()
            let offered = addButton.waitForExistence(timeout: 10)
            print("NN remove reoffered after foreground=\(offered)")
            XCTAssertFalse(offered, "a removed timer was offered again")
            app.terminate()
            app.launch()
            XCTAssertTrue(tab(app, "mine").waitForExistence(timeout: 15))
            XCTAssertFalse(addButton.waitForExistence(timeout: 8), "a removed timer was offered at launch")
            print("NN remove stays answered=\(!addButton.exists)")
            return
        }
        if env["NN_ANSWER"] == "kill" {
            // Never answered: the app goes away with the offer up, then opens again.
            app.terminate()
            app.launch()
            XCTAssertTrue(tab(app, "mine").waitForExistence(timeout: 15))
            // Owner's pick 1: the same offer, still needing Add or Not Now.
            let offered = addButton.waitForExistence(timeout: 25)
            print("NN kill reoffered=\(offered)")
            let c = XCTAttachment(screenshot: app.screenshot()); c.name = "After relaunch"; c.lifetime = .keepAlways; add(c)
            XCTAssertTrue(offered, "the unanswered offer wasn't shown again")
            guard offered else { return }
            // NN_QUICK=1: Not Now at once, before the re-offer's accept can land.
            if env["NN_QUICK"] != "1" {
                sleep(4)
                let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
                top.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)))
                sleep(2)
                XCTAssertTrue(addButton.exists, "a swipe closed the re-offered join")
                print("NN kill swipe kept=\(addButton.exists)")
            }
            app.buttons["Not Now"].tap()
            XCTAssertTrue(addButton.waitForNonExistence(timeout: 10))
            // Answered: not offered at the next launch.
            app.terminate()
            app.launch()
            XCTAssertTrue(tab(app, "mine").waitForExistence(timeout: 15))
            sleep(6)
            XCTAssertFalse(addButton.exists, "an answered offer came back")
            print("NN kill answered stays answered=\(!addButton.exists)")
            return
        }
        if env["NN_ANSWER"] == "add" {
            addButton.tap()
            XCTAssertTrue(addButton.waitForNonExistence(timeout: 10))
            tab(app, "shared").tap()
            let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 15), "added: in Shared")
            print("NN added inShared=\(row.exists)")
        } else {
            app.buttons["Not Now"].tap()
            XCTAssertTrue(addButton.waitForNonExistence(timeout: 10))
            sleep(3)
            let anywhere = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
            XCTAssertFalse(anywhere.exists, "Not Now left it in Mine")
            tab(app, "shared").tap()
            sleep(2)
            XCTAssertFalse(anywhere.exists, "Not Now left it in Shared")
            print("NN notnow gone=\(!anywhere.exists)")
        }
        let b = XCTAttachment(screenshot: app.screenshot()); b.name = "After answer"; b.lifetime = .keepAlways; add(b)
    }

    /// Turns Airplane Mode on or off from Control Center (device only). Returns the state
    /// read back, nil when the switch wasn't found (its labels are printed).
    /// Whether this phone has a usable network path right now (the test runner's view,
    /// which is the phone's).
    /// The cable to the Mac is itself a network interface (Xcode's device tunnel), so
    /// only Wi-Fi and cellular count.
    nonisolated static func networkReachable(timeout: TimeInterval = 3) -> Bool {
        let monitor = NWPathMonitor(prohibitedInterfaceTypes: [.wiredEthernet, .other, .loopback])
        let done = DispatchSemaphore(value: 0)
        let result = OSAllocatedUnfairLock(initialState: false)
        monitor.pathUpdateHandler = { path in
            let kinds = path.availableInterfaces.map { "\($0.name):\($0.type)" }
            print("NN path status=\(path.status) wifi=\(path.usesInterfaceType(.wifi)) cell=\(path.usesInterfaceType(.cellular)) interfaces=\(kinds)")
            result.withLock { $0 = path.status == .satisfied }
            done.signal()
        }
        monitor.start(queue: DispatchQueue(label: "nn.path"))
        _ = done.wait(timeout: .now() + timeout)
        monitor.cancel()
        return result.withLock { $0 }
    }

    @MainActor
    @discardableResult
    func setAirplaneMode(_ on: Bool) -> Bool? {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let start = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.005))
        start.press(forDuration: 0.05, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.6)))
        sleep(2)
        let toggle = springboard.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == 'airplane-mode-button' OR label == 'Airplane Mode'")).firstMatch
        guard toggle.waitForExistence(timeout: 5) else {
            print("NN airplane switch not found; labels: \(springboard.buttons.allElementsBoundByIndex.prefix(40).map(\.label))")
            XCUIDevice.shared.press(.home)
            return nil
        }
        // Reads "On"/"Off" on iOS 27 (1/0 elsewhere).
        func isOn() -> Bool { ["1", "On"].contains(toggle.value as? String ?? "") || toggle.isSelected }
        if isOn() != on { toggle.tap(); sleep(2) }
        let state = isOn()
        print("NN airplane wanted=\(on) now=\(state) value=\(String(describing: toggle.value))")
        // iOS can keep Wi-Fi on in Airplane Mode: offline means Wi-Fi off too, and back
        // online means it's on again.
        // The tile is the element "wifi-button" (type other, value On/Off); an image with id "wifi"
        // (the status bar icon) also matches a looser query and does nothing on a tap.
        let wifi = springboard.descendants(matching: .any)["wifi-button"]
        if wifi.waitForExistence(timeout: 3) {
            func wifiOn() -> Bool { (wifi.value as? String) == "On" || (wifi.value as? String) == "1" }
            if wifiOn() == on { wifi.tap(); sleep(on ? 3 : 12) }
            print("NN wifi wanted=\(!on) now=\(wifiOn()) value=\(String(describing: wifi.value))")
        } else {
            print("NN wifi tile not found")
        }
        print("NN network online=\(Self.networkReachable())")
        // Close Control Center.
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9))
            .press(forDuration: 0.05, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)))
        sleep(1)
        return state
    }

    /// An invite answered while its accept is still in flight (device only; NN_URL from
    /// the `nn-invite` role; the app holds the accept with `-DebugAcceptDelay`). NN_SLOW:
    /// - `notnow`: Not Now during the hold: the accept stops, nothing joins.
    /// - `add`: Add during the hold: Shared shows it joining, then it joins.
    /// - `kill`: Not Now, then Timer killed during the hold and opened again: the
    ///   declined offer is settled by a metadata read (not on the share: forgotten).
    /// - `late`: held after the gate: Not Now while the accept goes ahead. It joins,
    ///   then leaves (the decline is honoured after the join).
    /// - `joinkill`: held after the join lands, before the link is saved: Not Now, then
    ///   killed. The relaunch finds the account on the share and hides it on this phone
    ///   (owner's pick: a declined offer found on the share is hidden, never left).
    @MainActor
    func testDeviceSlowAccept() throws {
        let env = ProcessInfo.processInfo.environment
        guard let mode = env["NN_SLOW"] else { throw XCTSkip("NN_SLOW not set") }
        guard let raw = env["NN_URL"], let parsed = URLComponents(string: raw) else { throw XCTSkip("NN_URL not set") }
        var own = URLComponents(string: "sharedtimer://share")!
        own.queryItems = parsed.queryItems
        let link = try XCTUnwrap(own.url)
        let label = parsed.queryItems?.first(where: { $0.name == "label" })?.value ?? "Not Now test"
        let app = XCUIApplication()
        let stage = ["late": "afterGate", "joinkill": "afterJoin"][mode] ?? "beforeGate"
        app.launchArguments = ["-DebugAcceptDelay", "12", "-DebugAcceptStage", stage]
        app.launch()
        XCTAssertTrue(tab(app, "mine").waitForExistence(timeout: 15))
        XCUIDevice.shared.system.open(link)
        let addButton = app.buttons["Add to My Timers"]
        XCTAssertTrue(addButton.waitForExistence(timeout: 15), "the Add sheet")
        // Past the metadata read (and, for joinkill, the accept itself), inside the hold.
        sleep(mode == "joinkill" ? 8 : 3)
        switch mode {
        case "late":
            app.buttons["Not Now"].tap()
            sleep(2)
            XCTAssertFalse(addButton.exists, "Not Now didn't close the sheet")
            sleep(30)  // the hold ends, the accept joins, the decline leaves
            let any = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
            print("NN slow late shown=\(any.exists)")
            XCTAssertFalse(any.exists, "the declined timer showed up")
        case "joinkill":
            app.buttons["Not Now"].tap()
            sleep(1)
            app.terminate()
            sleep(5)
            app.launchArguments = []
            app.launch()
            XCTAssertTrue(tab(app, "mine").waitForExistence(timeout: 15))
            let offered = addButton.waitForExistence(timeout: 15)
            print("NN slow joinkill reoffered=\(offered)")
            XCTAssertFalse(offered, "a declined offer was shown again")
            sleep(15)  // the membership check, then hide
            let any = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
            print("NN slow joinkill shown=\(any.exists)")
            XCTAssertFalse(any.exists, "the declined timer showed up")
        case "add":
            addButton.tap()
            if !tab(app, "shared").waitForExistence(timeout: 5) { XCTFail("no Shared tab"); return }
            tab(app, "shared").tap()
            let joining = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'joining-'")).firstMatch
            let shown = joining.waitForExistence(timeout: 6)
            print("NN slow add joiningRow=\(shown)")
            XCTAssertTrue(shown, "no Joining row while the accept is in flight")
            let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
            let joined = row.waitForExistence(timeout: 40)
            print("NN slow add joined=\(joined)")
            XCTAssertTrue(joined, "it never joined")
        case "kill":
            app.buttons["Not Now"].tap()
            sleep(1)
            app.terminate()
            sleep(15)  // the hold would have ended; the process is gone
            app.launchArguments = []
            app.launch()
            XCTAssertTrue(tab(app, "mine").waitForExistence(timeout: 15))
            let offered = addButton.waitForExistence(timeout: 15)
            print("NN slow kill reoffered=\(offered)")
            XCTAssertFalse(offered, "a declined offer was shown again")
            sleep(10)  // the membership check
        default:
            app.buttons["Not Now"].tap()
            sleep(2)
            XCTAssertFalse(addButton.exists, "Not Now didn't close the sheet")
            sleep(20)  // the hold ends; the accept must stop there
            let any = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
            print("NN slow notnow shown=\(any.exists)")
            XCTAssertFalse(any.exists, "the declined timer showed up")
        }
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = "Slow accept \(mode)"; a.lifetime = .keepAlways; add(a)
    }

    /// An invite answered with no connection (device only; NN_URL from the `nn-invite`
    /// role on the other phone). NN_OFFLINE:
    /// - `probe`: Airplane Mode on and off, nothing else.
    /// - `notnow`: opened and Not Now while offline; back online it isn't offered again.
    /// - `rejoin`: opened online (joins), app closed, reopened offline: offered again;
    ///   Not Now offline; the leave goes out once online.
    /// - `add`: Add while offline: Shared shows it joining; online, it joins.
    /// Airplane Mode is always turned off at the end, failed or not.
    @MainActor
    func testDeviceOfflineInvite() throws {
        let env = ProcessInfo.processInfo.environment
        guard let mode = env["NN_OFFLINE"] else { throw XCTSkip("NN_OFFLINE not set") }
        addTeardownBlock { @MainActor in
            for _ in 0..<2 where self.setAirplaneMode(false) != false { sleep(2) }
        }
        if mode == "state" {
            print("NN state online=\(Self.networkReachable())")
            return
        }
        if mode == "probe" {
            XCTAssertEqual(setAirplaneMode(true), true)
            XCTAssertFalse(Self.networkReachable(), "still online with Airplane Mode on")
            sleep(3)
            XCTAssertEqual(setAirplaneMode(false), false)
            return
        }
        guard let raw = env["NN_URL"], let parsed = URLComponents(string: raw) else { throw XCTSkip("NN_URL not set") }
        var own = URLComponents(string: "sharedtimer://share")!
        own.queryItems = parsed.queryItems
        let link = try XCTUnwrap(own.url)
        let label = parsed.queryItems?.first(where: { $0.name == "label" })?.value ?? "Not Now test"
        let app = XCUIApplication()
        let addButton = app.buttons["Add to My Timers"]
        let anywhere = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
        func shot(_ name: String) {
            let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
        }
        func backOnline() {
            XCTAssertEqual(setAirplaneMode(false), false, "Airplane Mode off")
            // Wi-Fi/cellular take a while to come back.
            sleep(20)
            XCUIDevice.shared.press(.home)
            sleep(3)
            app.activate()
        }
        switch mode {
        case "notnow":
            app.launch()
            XCTAssertTrue(tab(app, "mine").waitForExistence(timeout: 15))
            XCTAssertEqual(setAirplaneMode(true), true, "Airplane Mode on")
            XCTAssertFalse(Self.networkReachable(), "still online with Airplane Mode on")
            app.activate()
            XCUIDevice.shared.system.open(link)
            XCTAssertTrue(addButton.waitForExistence(timeout: 15), "the Add sheet offline")
            sleep(8)  // the accept fails (no network)
            shot("Offline offer")
            app.buttons["Not Now"].tap()
            XCTAssertTrue(addButton.waitForNonExistence(timeout: 10))
            backOnline()
            let offered = addButton.waitForExistence(timeout: 15)
            print("NN offline notnow reoffered online=\(offered)")
            XCTAssertFalse(offered, "an offline Not Now was offered again")
            tab(app, "shared").tap()
            sleep(15)  // a pull
            print("NN offline notnow absent=\(!anywhere.exists)")
            XCTAssertFalse(anywhere.exists, "an offline Not Now came into Shared")
            shot("Online after Not Now")
        case "rejoin":
            app.launch()
            XCTAssertTrue(tab(app, "mine").waitForExistence(timeout: 15))
            XCUIDevice.shared.system.open(link)
            let headline = app.staticTexts.matching(NSPredicate(format: "label ENDSWITH %@", "invited you")).firstMatch
            XCTAssertTrue(headline.waitForExistence(timeout: 30), "joined online")
            app.terminate()
            XCTAssertEqual(setAirplaneMode(true), true, "Airplane Mode on")
            XCTAssertFalse(Self.networkReachable(), "still online with Airplane Mode on")
            app.launch()
            let offered = addButton.waitForExistence(timeout: 25)
            print("NN offline rejoin reoffered=\(offered)")
            XCTAssertTrue(offered, "not offered again offline")
            sleep(6)
            // Still joined: a swipe doesn't close it.
            let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
            top.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)))
            sleep(2)
            print("NN offline rejoin swipe kept=\(addButton.exists)")
            XCTAssertTrue(addButton.exists, "a swipe closed a joined offer offline")
            shot("Offline re-offer")
            app.buttons["Not Now"].tap()
            XCTAssertTrue(addButton.waitForNonExistence(timeout: 10))
            backOnline()
            sleep(20)  // the queued leave goes out
            let again = addButton.exists
            print("NN offline rejoin reoffered online=\(again) absent=\(!anywhere.exists)")
            XCTAssertFalse(again, "offered again after Not Now")
            XCTAssertFalse(anywhere.exists, "Not Now left it here")
        case "add":
            app.launch()
            XCTAssertTrue(tab(app, "mine").waitForExistence(timeout: 15))
            XCTAssertEqual(setAirplaneMode(true), true, "Airplane Mode on")
            XCTAssertFalse(Self.networkReachable(), "still online with Airplane Mode on")
            app.activate()
            XCUIDevice.shared.system.open(link)
            XCTAssertTrue(addButton.waitForExistence(timeout: 15), "the Add sheet offline")
            sleep(8)
            addButton.tap()
            XCTAssertTrue(addButton.waitForNonExistence(timeout: 10))
            tab(app, "shared").tap()
            let joining = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "joining-")).firstMatch
            let showsJoining = joining.waitForExistence(timeout: 10)
            print("NN offline add joiningRow=\(showsJoining)")
            XCTAssertTrue(showsJoining, "no Joining row offline")
            shot("Offline add: Joining")
            backOnline()
            tab(app, "shared").tap()
            let joined = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
            var done = false
            for _ in 0..<12 where !done {
                sleep(5)
                done = joined.exists && !joining.exists
            }
            print("NN offline add joined=\(done)")
            XCTAssertTrue(done, "it didn't join once online")
            shot("Online: joined")
        default:
            XCTFail("unknown NN_OFFLINE \(mode)")
        }
    }

    /// Owner's pick 5 (2026-12-20): a copy whose live link waits for iCloud shows in
    /// Shared as "Joining…", and Share Another Timer sits under the list. Default,
    /// largest text and Arabic.
    @MainActor
    func testJoiningRowAndShareAnother() throws {
        var looks: [(String, [String])] = [
            ("default", []),
            ("largest text", ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        ]
        // On iPad the sidebar's Show Sidebar button is found by its English label.
        if UIDevice.current.userInterfaceIdiom == .phone { looks.append(("Arabic", ["-AppleLanguages", "(ar)", "-AppleLocale", "ar_SA"])) }
        for (name, extra) in looks {
            let app = XCUIApplication()
            // An instance left running (an earlier run's last launch) was sometimes the
            // one driven, without the seed (seen in the app's log: no arguments).
            app.terminate()
            app.launchArguments = ["-SeedJoining", "Joining Pasta"] + extra
            app.launch()
            revealSidebarIfNeeded(app)
            // The tab bar finds items by their (translated) label on iPhone.
            let shared = name == "Arabic" && UIDevice.current.userInterfaceIdiom == .phone
                ? app.tabBars.buttons["المشتركة"] : tab(app, "shared")
            XCTAssertTrue(shared.waitForExistence(timeout: 10), "\(name): Shared tab")
            shared.tap()
            let row = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "joining-joining-seed")).firstMatch
            if !row.waitForExistence(timeout: 10) {
                // Every other run on an existing install, the process driven had been
                // started without any arguments (its own log said so), so nothing was
                // seeded. Launch once more. (Not only when Shared shows its empty screen:
                // timers other tests left on the simulator kept that from showing, and
                // the retry never ran.)
                app.terminate()
                app.launch()
                revealSidebarIfNeeded(app)
                XCTAssertTrue(shared.waitForExistence(timeout: 10))
                shared.tap()
            }
            XCTAssertTrue(row.waitForExistence(timeout: 10), "\(name): Joining row")
            let another = app.descendants(matching: .any).matching(identifier: "shareAnother").firstMatch
            // Swipe the list itself: on iPad the window's middle is the detail column
            // ("Choose a timer"), and swiping there left the list unscrolled at the
            // largest text on the 11-inch.
            let list = app.collectionViews.containing(NSPredicate(format: "identifier BEGINSWITH %@", "joining-joining-seed")).firstMatch
            for _ in 0..<4 where !another.isHittable { list.exists ? list.swipeUp() : app.swipeUp() }
            XCTAssertTrue(another.exists, "\(name): Share Another Timer")
            let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = "Shared, joining (\(name))"; a.lifetime = .keepAlways; add(a)
            if name == "default" {
                another.tap()
                XCTAssertTrue(app.navigationBars["Share a Timer"].waitForExistence(timeout: 5), "Share Another opens the picker")
                let b = XCTAttachment(screenshot: app.screenshot()); b.name = "Share another: picker"; b.lifetime = .keepAlways; add(b)
            }
            app.terminate()
        }
        // No plain relaunch here: the next run's first launch then came up without its
        // arguments (alternate runs failed). Any later launch removes the seed.
    }

    /// E4 (owner's pick B): a timer shared with this person that a pull removed is told
    /// once, at the next open.
    @MainActor
    func testGoneShareIsToldOnce() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-SeedGoneShare", "Gone Pasta", "-SharingNoteStays"]
        app.launch()
        let note = app.descendants(matching: .any).matching(identifier: "sharingNote").firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 10))
        XCTAssertEqual(note.label, "“Gone Pasta” is no longer shared with you.")
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = "No longer shared"; a.lifetime = .keepAlways; add(a)
        app.terminate()
        app.launchArguments = ["-SharingNoteStays"]
        app.launch()
        XCTAssertTrue(tab(app, "mine").waitForExistence(timeout: 10) || app.buttons["Show Sidebar"].exists)
        XCTAssertFalse(note.waitForExistence(timeout: 3), "told once")
    }

    /// A8 (owner's pick B): on iPad, opening a timer keeps the sidebar where it is: the
    /// timer shows in the detail column beside History. History's Open and a timer link
    /// both go through `openTimerDetails`; the link is the one a test can drive.
    @MainActor
    func testIPadOpenKeepsHistorySelected() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("iPad only") }
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = XCUIApplication()
        let id = UUID().uuidString
        var share = URLComponents(string: "https://mirrornotes.org/timer")!
        share.queryItems = [
            URLQueryItem(name: "id", value: id),
            URLQueryItem(name: "label", value: "Kept History"),
            URLQueryItem(name: "end", value: String(Date().addingTimeInterval(900).timeIntervalSince1970)),
            URLQueryItem(name: "dur", value: "900"),
            URLQueryItem(name: "kind", value: "timer"),
            URLQueryItem(name: "alarm", value: "0"),
            URLQueryItem(name: "vib", value: "0")
        ]
        widgetTestURL = try XCTUnwrap(URL(string: "sharedtimer://timer/" + id))
        app.open(try XCTUnwrap(share.url))
        let addButton = app.buttons["Add to My Timers"]
        XCTAssertTrue(addButton.waitForExistence(timeout: 10))
        addButton.tap()
        if app.alerts.buttons["Not Now"].waitForExistence(timeout: 2) { app.alerts.buttons["Not Now"].tap() }
        let history = tab(app, "history")
        XCTAssertTrue(history.waitForExistence(timeout: 10))
        history.tap()
        XCTAssertTrue(history.waitForSelected(timeout: 3))
        // Not `app.open`: it relaunches the app.
        XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "sharedtimer://timer/" + id)))
        XCTAssertTrue(app.buttons["Share"].waitForExistence(timeout: 10), "the timer opened in the detail column")
        XCTAssertTrue(app.staticTexts["Kept History"].exists)
        XCTAssertTrue(history.isSelected, "History stays selected")
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = "iPad: opened beside History"; a.lifetime = .keepAlways; add(a)
    }

    /// The New panel above the system tab bar at the largest text size and in landscape:
    /// every choice reachable, × still tappable (screenshots).
    @MainActor
    func testNewPanelClearsTheTabBar() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("iPhone's tab bar") }
        defer { XCUIDevice.shared.orientation = .portrait }
        // The backdrop is the tab's own screen blurred edge to edge, under the bar too:
        // seen over a seeded History.
        do {
            let app = XCUIApplication()
            app.launchArguments = ["-SeedHistory"]
            app.launch()
            XCTAssertTrue(openHistory(app))
            sleep(1)
            plusButton(app).tap()
            XCTAssertTrue(app.buttons["New Timer"].waitForExistence(timeout: 3))
            sleep(1)
            let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = "New panel over History"; a.lifetime = .keepAlways; add(a)
            // A tap on the backdrop beside the bar's capsules closes the panel.
            let f = app.frame
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: f.width * 0.5, dy: f.height * 0.2)).tap()
            XCTAssertTrue(app.buttons["New Timer"].waitForNonExistence(timeout: 3), "a tap outside closes it")
            app.terminate()
        }
        for (name, args, landscape) in [("largest text", ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"], false),
                                        ("landscape", [String](), true)] {
            XCUIDevice.shared.orientation = landscape ? .landscapeLeft : .portrait
            let app = XCUIApplication()
            app.launchArguments = args
            app.launch()
            let plus = plusButton(app)
            XCTAssertTrue(plus.waitForExistence(timeout: 10), name)
            plus.tap()
            XCTAssertTrue(app.buttons["New Timer"].waitForExistence(timeout: 3), name)
            sleep(1)
            let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = "New panel, \(name)"; a.lifetime = .keepAlways; add(a)
            XCTAssertTrue(plusButton(app).isHittable, "× reachable, \(name)")
            // Every choice can be reached, the first ones at once and the rest by
            // scrolling the panel, and none sits under the tab bar. (XCUI frames aren't in
            // the turned screen's coordinates in landscape, so there only hittability.)
            let barTop = landscape ? .greatestFiniteMagnitude : app.tabBars.firstMatch.frame.minY
            XCTAssertTrue(app.buttons["New Timer"].isHittable, "Timer shows first, \(name)")
            // Hittability is unreliable in landscape too (XCUI's coordinates); there the
            // screenshots before and after scrolling are the check.
            for item in landscape ? [] : ["New Timer", "New Countdown", "New Sequence", "New Celebration", "Days Since…", "Stopwatch", "From Calendar"] {
                let e = app.buttons[item]
                var tries = 0
                while !(e.isHittable && e.frame.maxY <= barTop + 1) && tries < 4 {
                    app.scrollViews["newPanelScroll"].swipeUp(velocity: .slow)
                    tries += 1
                }
                XCTAssertTrue(e.isHittable && e.frame.maxY <= barTop + 1, "\(item) reachable above the bar, \(name)")
            }
            if landscape {
                for _ in 0..<2 { app.scrollViews["newPanelScroll"].swipeUp(velocity: .slow) }
                for item in ["Days Since…", "Stopwatch", "From Calendar"] { XCTAssertTrue(app.buttons[item].exists, item) }
            }
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.name = "New panel scrolled, \(name)"; shot.lifetime = .keepAlways; add(shot)
            plusButton(app).tap()
            XCTAssertTrue(app.buttons["New Timer"].waitForNonExistence(timeout: 3), name)
            app.terminate()
        }
        XCUIDevice.shared.orientation = .portrait
    }

    /// The native pass (owner, 2026-12-18): screenshots of Settings' form, the + panel,
    /// History's segmented switch and a celebration effect playing in New Celebration
    /// when it's picked.
    @MainActor
    func testNativeScreensAndEffectPreview() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("iPhone screens") }
        let app = XCUIApplication()
        app.launch()
        func shot(_ name: String) { let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a) }
        let plus = plusButton(app)
        XCTAssertTrue(plus.waitForExistence(timeout: 10))
        shot("Mine")

        app.buttons["Settings"].firstMatch.tap()
        XCTAssertTrue(app.textFields["nameRow"].waitForExistence(timeout: 5))
        shot("Settings")
        app.swipeUp()
        shot("Settings, scrolled")
        app.buttons["Done"].firstMatch.tap()

        XCTAssertTrue(openHistory(app))
        // The switch shows once there's history to switch between.
        _ = app.segmentedControls.buttons["Stats"].waitForExistence(timeout: 3)
        shot("History")
        closeHistory(app)

        plus.tap()
        XCTAssertTrue(app.buttons["New Celebration"].waitForExistence(timeout: 3))
        shot("New panel")
        app.buttons["New Celebration"].tap()
        let fireworks = app.buttons["effect-fireworks"]
        var scrolls = 0
        while !fireworks.isHittable && scrolls < 5 { app.swipeUp(); scrolls += 1 }
        XCTAssertTrue(fireworks.isHittable)
        fireworks.tap()
        usleep(900_000)
        shot("Effect preview: fireworks")
        app.buttons["effect-confetti"].tap()
        usleep(1_200_000)
        shot("Effect preview: confetti")
        // The preview lets touches through: a tap reaches the chip under it.
        app.buttons["effect-fireworks"].tap()
        XCTAssertTrue(app.buttons["effect-fireworks"].waitForSelected(timeout: 2), "the preview takes no touches")
        app.buttons["Cancel"].firstMatch.tap()
    }

    /// Glass Room G2: "+" opens the glass New panel and turns into ×; a tap outside or ×
    /// closes it; From Calendar opens New Countdown straight into Import from Calendar.
    /// 1.0.18 Ready at (picks A + B, way in 1): + → Ready at makes a plan (board A), its
    /// row sits at the top of Mine, the plan screen (board B) starts the next item as an
    /// ordinary timer, and Delete Plan leaves that timer running.
    @MainActor
    func testReadyAtPlanStartsItsItems() throws {
        let app = XCUIApplication()
        app.launch()
        let name = "Plan \(Int.random(in: 1000...9999))"
        let item = "Pasta \(Int.random(in: 1000...9999))"
        let plus = plusButton(app)
        XCTAssertTrue(plus.waitForExistence(timeout: 10))
        plus.tap()
        let choice = app.buttons["New Ready At"]
        XCTAssertTrue(choice.waitForExistence(timeout: 5), "Ready at is a choice in the New panel")
        choice.tap()
        let planName = app.textFields["planName"]
        XCTAssertTrue(planName.waitForExistence(timeout: 5))
        planName.tap()
        planName.typeText(name)
        let itemField = app.textFields["Name, like Potatoes"]
        XCTAssertTrue(itemField.waitForExistence(timeout: 3))
        // On iPad the sheet slides while the keyboard comes up: a tap mid-slide misses.
        for _ in 0..<4 where !(itemField.value(forKey: "hasKeyboardFocus") as? Bool ?? false) {
            itemField.tap()
            sleep(1)
        }
        itemField.typeText(item)
        let made = XCTAttachment(screenshot: app.screenshot()); made.name = "Ready at A"; made.lifetime = .keepAlways; add(made)
        // An upright iPhone and the iPad keep the picked layout while typing: the big
        // Start at the foot, never the top bar (that's the open Duo's and a turned
        // phone's).
        XCTAssertFalse(app.navigationBars.buttons["planStart"].exists, "the big Start stays while typing")
        let start = app.buttons["planStart"]
        XCTAssertTrue(start.isEnabled)
        start.tap()

        let row = app.descendants(matching: .any)["planRow-\(name)"]
        XCTAssertTrue(row.waitForExistence(timeout: 8), "the plan is a row on Mine")
        XCTAssertTrue(row.value as? String ?? "" != "", "the row says what's next")
        let mine = XCTAttachment(screenshot: app.screenshot()); mine.name = "Ready at on Mine"; mine.lifetime = .keepAlways; add(mine)

        row.tap()
        let startNow = app.buttons["planStartNow"]
        XCTAssertTrue(startNow.waitForExistence(timeout: 5), "the plan screen offers the next start")
        let planShot = XCTAttachment(screenshot: app.screenshot()); planShot.name = "Ready at B"; planShot.lifetime = .keepAlways; add(planShot)
        startNow.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label ==[c] %@", "Everything's started")).firstMatch
            .waitForExistence(timeout: 8), "the only item started")
        let started = XCTAttachment(screenshot: app.screenshot()); started.name = "Ready at B, started"; started.lifetime = .keepAlways; add(started)

        // Delete the plan; its timer keeps running.
        app.buttons["More"].tap()
        app.buttons["Delete Plan"].firstMatch.tap()
        let confirm = app.buttons.matching(NSPredicate(format: "label == %@", "Delete Plan")).element(boundBy: 0)
        XCTAssertTrue(confirm.waitForExistence(timeout: 3))
        confirm.tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 8), "the plan's row went")
        let card = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", item)).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 8), "the item's timer is on Mine")
        card.tap()
        let delete = app.buttons["Delete"]
        if delete.waitForExistence(timeout: 5) {
            if !delete.isHittable { app.swipeUp() }
            delete.tap()
        }
        app.terminate()
    }

    /// 1.0.18 Ready at, device only (AlarmKit): a seeded plan's start alarm rings 25 s
    /// after launch with the app in the background; its Start makes the item's timer.
    /// `TEST_RUNNER_START_LOCKED=1` locks the phone first and checks the Lock Screen
    /// card instead (unlock it afterwards; the next launch removes the seed).
    @MainActor
    func testDeviceStartAlarmStartsTheItem() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("AlarmKit alarms ring only on a device")
        #else
        let locked = ProcessInfo.processInfo.environment["START_LOCKED"] == "1"
        let app = XCUIApplication()
        app.launchArguments = ["-SeedReadyPlan", "25"]
        app.launch()
        sleep(3)
        XCUIDevice.shared.press(.home)
        if locked { XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton")) }
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let start = springboard.buttons.matching(NSPredicate(format: "label == %@", "Start")).firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 60), "the start alarm rang with a Start button")
        let rang = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); rang.name = "Start alarm"; rang.lifetime = .keepAlways; add(rang)
        XCTAssertTrue(springboard.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Potatoes test")).firstMatch.exists,
                      "its title names the item")
        start.tap()
        sleep(4)
        let after = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); after.name = "After Start"; after.lifetime = .keepAlways; add(after)
        if locked {
            // The timer's own AlarmKit card now counts down on the Lock Screen.
            XCTAssertTrue(springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Potatoes test")).firstMatch
                .waitForExistence(timeout: 10), "the item's timer runs")
            return
        }
        app.activate()
        let card = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "Potatoes test")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10), "Start made the item's timer")
        let mine = XCTAttachment(screenshot: app.screenshot()); mine.name = "Mine after Start"; mine.lifetime = .keepAlways; add(mine)
        // Clean up: -ClearReadyPlanSeeds removes the seed, its timer and alarms.
        app.terminate()
        app.launchArguments = ["-ClearReadyPlanSeeds"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "Potatoes test")).firstMatch
            .waitForNonExistence(timeout: 10))
        app.terminate()
        #endif
    }

    /// Ready at without AlarmKit (the simulator): each start is a notification whose
    /// Start action makes the item's timer, and a tap on one opens the plan, even on a
    /// cold launch.
    @MainActor
    func testReadyAtNotificationStartsAndOpens() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("A device with AlarmKit gets the start alarm instead")
        #else
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let app = XCUIApplication()
        func banner() -> XCUIElement {
            springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Start Potatoes test")).firstMatch
        }

        // A process the simulator started in the background (no arguments) was once
        // taken over by launch(), so the seed never ran: relaunch until it shows.
        func launchSeeded(_ seconds: Int) {
            for _ in 0..<3 {
                app.launchArguments = ["-SeedReadyPlan", "\(seconds)"]
                app.launch()
                if app.descendants(matching: .any)["planRow-Dinner test"].waitForExistence(timeout: 6) { return }
                app.terminate()
            }
            XCTFail("the seeded plan never showed")
        }
        // -ClearReadyPlanSeeds removes the seeds and their timers. Before the test too: a
        // plan an earlier failed run left showed as "the seeded plan" while no seed ran
        // (iPad Air 13, 2026-12-26), and its start had passed, so nothing arrived.
        func clearSeeds() {
            app.terminate()
            app.launchArguments = ["-ClearReadyPlanSeeds"]
            app.launch()
            XCTAssertTrue(app.descendants(matching: .any)["planRow-Dinner test"].waitForNonExistence(timeout: 10), "the seeds were cleared")
            app.terminate()
        }
        clearSeeds()
        addTeardownBlock { @MainActor in clearSeeds() }

        // 1. Start from the notification.
        launchSeeded(20)
        // A first run asks for notification permission.
        let allow = springboard.buttons["Allow"]
        if allow.waitForExistence(timeout: 4) { allow.tap() }
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(banner().waitForExistence(timeout: 40), "the start notification arrived")
        let shown = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shown.name = "Start notification"; shown.lifetime = .keepAlways; add(shown)
        banner().press(forDuration: 1.2)
        let start = springboard.buttons["Start"]
        if !start.waitForExistence(timeout: 5) {
            // The banner left before the press (iPad Air 13: found, then gone from the
            // screenshot): the notification waits in Notification Center.
            springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.001))
                .press(forDuration: 0.1, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.6)))
            if banner().waitForExistence(timeout: 5) { banner().press(forDuration: 1.2) }
        }
        XCTAssertTrue(start.waitForExistence(timeout: 5), "the notification offers Start")
        let actions = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); actions.name = "Its actions"; actions.lifetime = .keepAlways; add(actions)
        start.tap()
        sleep(3)
        app.activate()
        let card = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "Potatoes test")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10), "Start made the item's timer")
        let mine = XCTAttachment(screenshot: app.screenshot()); mine.name = "Mine after Start"; mine.lifetime = .keepAlways; add(mine)

        // 2. A tap with Timer not running opens the plan.
        app.terminate()
        launchSeeded(15)
        app.terminate()
        XCTAssertTrue(banner().waitForExistence(timeout: 40), "the second start notification arrived")
        banner().tap()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        XCTAssertTrue(app.buttons["planStartNow"].waitForExistence(timeout: 10), "the tap opened the plan")
        let opened = XCTAttachment(screenshot: app.screenshot()); opened.name = "Plan opened from the notification"; opened.lifetime = .keepAlways; add(opened)

        // Clean up: the teardown block clears the seeds (and the timer Start made).
        #endif
    }

    /// 1.0.18 typing bar (pick B; iPad pick 2, a popover): what's typed shows as a
    /// preview, which opens New Timer filled in; Start makes it as typed.
    @MainActor
    func testTypingBarStartsWhatWasTyped() throws {
        let app = XCUIApplication()
        app.launch()
        let name = "Typed tea \(Int.random(in: 1000...9999))"
        let plus = plusButton(app)
        XCTAssertTrue(plus.waitForExistence(timeout: 10))
        plus.tap()
        let field = app.textFields["quickEntryField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), "the field is in the panel")
        field.tap()
        field.typeText(name + " 4 min")
        let preview = app.buttons["quickEntryPreview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        XCTAssertTrue(preview.label.contains(name), preview.label)
        XCTAssertTrue(preview.label.contains("4:00"), preview.label)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Typing bar"; shot.lifetime = .keepAlways; add(shot)

        // The preview opens New Timer filled in.
        preview.tap()
        XCTAssertTrue(app.navigationBars["New Timer"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.textFields.matching(NSPredicate(format: "value == %@", name)).firstMatch.waitForExistence(timeout: 3), "the name came along")
        let sheet = XCTAttachment(screenshot: app.screenshot()); sheet.name = "Typing bar: Change"; sheet.lifetime = .keepAlways; add(sheet)
        app.navigationBars["New Timer"].buttons["Cancel"].tap()

        // Start makes it as typed.
        XCTAssertTrue(plus.waitForExistence(timeout: 5))
        plus.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String ?? "", field.placeholderValue ?? "", "a closed panel forgets what was typed")
        field.tap()
        field.typeText(name + " 4 min")
        let start = app.buttons["quickEntryStart"]
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        start.tap()
        let card = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 8), "the timer is on Mine")

        // Remove it.
        card.tap()
        let delete = app.buttons["Delete"]
        if delete.waitForExistence(timeout: 5) {
            if !delete.isHittable { app.swipeUp() }
            delete.tap()
        }
        app.terminate()
    }

    @MainActor
    func testPlusMenuOffersEveryNewThing() throws {
        let app = XCUIApplication()
        app.launch()
        let plus = plusButton(app)
        XCTAssertTrue(plus.waitForExistence(timeout: 10))
        plus.tap()
        for id in ["New Timer", "New Countdown", "New Sequence", "Days Since…", "Stopwatch", "From Calendar", "New Celebration"] {
            XCTAssertTrue(app.buttons[id].waitForExistence(timeout: 3), id)
        }
        // iPad's + is a popover with the same panel (no ×): its seven choices, then From Calendar.
        if UIDevice.current.userInterfaceIdiom != .phone {
            app.buttons["From Calendar"].tap()
            XCTAssertTrue(app.navigationBars["Import from Calendar"].waitForExistence(timeout: 8))
            app.terminate()
            return
        }
        XCTAssertEqual(plus.label, "Close")
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Plus menu"; shot.lifetime = .keepAlways; add(shot)
        plus.tap()
        XCTAssertTrue(app.buttons["New Timer"].waitForNonExistence(timeout: 3))
        XCTAssertEqual(plus.label, "New")

        // A tap outside the panel closes it too.
        plus.tap()
        XCTAssertTrue(app.buttons["New Timer"].waitForExistence(timeout: 3))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).tap()
        XCTAssertTrue(app.buttons["New Timer"].waitForNonExistence(timeout: 3))

        // The big choices open their sheets.
        plus.tap()
        app.buttons["New Timer"].tap()
        XCTAssertTrue(app.navigationBars["New Timer"].waitForExistence(timeout: 5))
        app.navigationBars["New Timer"].buttons["Cancel"].tap()
        XCTAssertTrue(plus.waitForExistence(timeout: 5))

        plus.tap()
        app.buttons["From Calendar"].tap()
        XCTAssertTrue(app.navigationBars["Import from Calendar"].waitForExistence(timeout: 8))
        app.terminate()
    }

    /// Christmas and Holidays sit among the presets and fill in their own values; the six
    /// chips wrap at the largest text and in Arabic (screenshots).
    @MainActor
    func testCelebrationPresetsIncludeChristmasAndHolidays() throws {
        #if targetEnvironment(simulator)
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("iPhone layout") }
        for (look, args) in [("default", [String]()),
                             ("largest text", ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]),
                             ("Arabic", ["-AppleLanguages", "(ar)", "-AppleLocale", "ar_SA"])] {
            let app = XCUIApplication()
            app.launchArguments = args
            app.launch()
            // The tab bar's "+" is labelled in the app's language ("جديد" in Arabic).
            let plus = app.tabBars.buttons.matching(NSPredicate(format: "label IN %@", ["New", "جديد"])).firstMatch
            XCTAssertTrue(plus.waitForExistence(timeout: 10), "+ (\(look))")
            plus.tap()
            let item = app.buttons["New Celebration"].firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 5))
            item.tap()
            let christmas = app.buttons["preset-christmas"]
            XCTAssertTrue(christmas.waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["preset-holidays"].exists)
            christmas.tap()
            if look == "default" {
                XCTAssertEqual(app.textFields["celebrationMessage"].value as? String, "Merry Christmas!")
                XCTAssertEqual(app.textFields["celebrationName"].value as? String, "Christmas")
            }
            let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Christmas preset, \(look)"; shot.lifetime = .keepAlways; add(shot)
            app.buttons["preset-holidays"].tap()
            if look == "default" {
                XCTAssertEqual(app.textFields["celebrationMessage"].value as? String, "Happy holidays!")
            }
            app.terminate()
        }
        #else
        throw XCTSkip("Simulator-only")
        #endif
    }

    /// Glass Room stage 9 (G10 and the moment): New Celebration from "+", presets fill
    /// the words; a seeded celebration reaching zero covers the app with its moment
    /// (Play again, Done), and Done leaves it finished, not shown again.
    @MainActor
    func testCelebrationComposeAndMoment() throws {
        #if targetEnvironment(simulator)
        let app = XCUIApplication()
        app.launchArguments += ["-SeedCelebration", "25"]
        app.launch()
        let plus = plusButton(app)
        XCTAssertTrue(plus.waitForExistence(timeout: 10))
        if UIDevice.current.userInterfaceIdiom == .pad {
            if !plus.isHittable { revealSidebarIfNeeded(app) }
            plusButton(app).tap()
        } else {
            plus.tap()
        }
        XCTAssertTrue(app.buttons["New Celebration"].firstMatch.waitForExistence(timeout: 5))
        app.buttons["New Celebration"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["New Celebration"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.textFields["celebrationMessage"].value as? String, "Happy New Year \(Calendar.current.component(.year, from: Date()) + 1)!")
        let compose = XCTAttachment(screenshot: app.screenshot()); compose.name = "G10 New Celebration"; compose.lifetime = .keepAlways; add(compose)
        app.buttons["preset-birthday"].tap()
        XCTAssertEqual(app.textFields["celebrationMessage"].value as? String, "Happy birthday!")
        XCTAssertTrue(app.staticTexts["Every year"].exists)
        app.navigationBars["New Celebration"].buttons["Cancel"].tap()

        XCTAssertTrue(app.staticTexts["Happy New Year 2027!"].waitForExistence(timeout: 40))
        sleep(1)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Celebration moment"; shot.lifetime = .keepAlways; add(shot)
        XCTAssertTrue(app.buttons["celebrationDone"].exists)
        XCTAssertTrue(app.buttons["celebrationNextYear"].exists)
        app.buttons["celebrationPlayAgain"].tap()
        app.buttons["celebrationDone"].tap()
        XCTAssertTrue(app.buttons["celebrationDone"].waitForNonExistence(timeout: 5))

        // Finished, it stays seen: reopening doesn't cover the app again.
        app.terminate()
        app.launchArguments = []
        app.launch()
        XCTAssertTrue(plusButton(app).waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["celebrationDone"].waitForExistence(timeout: 3))

        // Remove the seeded timer.
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'New Year'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        let delete = app.buttons["Delete"]
        XCTAssertTrue(delete.waitForExistence(timeout: 5))
        let finish = XCTAttachment(screenshot: app.screenshot()); finish.name = "Celebration finished detail"; finish.lifetime = .keepAlways; add(finish)
        delete.tap()
        if app.buttons["Delete"].waitForExistence(timeout: 2), app.alerts.count + app.sheets.count > 0 { app.buttons["Delete"].firstMatch.tap() }
        app.terminate()
        #else
        throw XCTSkip("Seeds are simulator-only")
        #endif
    }

    /// Re-audit HIGH: a sequence phase ringing in the app while its own screen is open.
    /// That screen has moved on to the next phase (no Stop of its own), so the banner's
    /// Stop must stay. With the banner hidden there, nothing on screen could silence it.
    @MainActor
    func testARingingSequenceKeepsAStopOnItsOwnScreen() throws {
        #if targetEnvironment(simulator)
        let app = XCUIApplication()
        let id = UUID().uuidString
        let label = "Ring seq \(id.prefix(4))"
        let phases: [[String: Any]] = [
            ["label": label, "kind": "timer", "duration": 25, "alarmEnabled": false, "vibrationEnabled": true],
            ["label": "Quiet next", "kind": "timer", "duration": 300, "alarmEnabled": false, "vibrationEnabled": false]
        ]
        let envelope: [String: Any] = ["version": 1, "sequence": ["phases": phases, "loopCount": 1, "phaseIndex": 0, "loopIndex": 0]]
        let json = try JSONSerialization.data(withJSONObject: envelope)
        var share = URLComponents(string: "https://mirrornotes.org/timer")!
        share.queryItems = [
            URLQueryItem(name: "id", value: id), URLQueryItem(name: "label", value: label),
            URLQueryItem(name: "end", value: String(Date().addingTimeInterval(25).timeIntervalSince1970)), URLQueryItem(name: "dur", value: "25"),
            URLQueryItem(name: "kind", value: "timer"), URLQueryItem(name: "alarm", value: "0"), URLQueryItem(name: "vib", value: "1"),
            URLQueryItem(name: "seq", value: String(data: json, encoding: .utf8))
        ]
        widgetTestURL = try XCTUnwrap(URL(string: "sharedtimer://timer/" + id))
        app.open(try XCTUnwrap(share.url))
        let addButton = app.buttons["Add to My Timers"]
        XCTAssertTrue(addButton.waitForExistence(timeout: 10))
        addButton.tap()
        if app.alerts.buttons["Not Now"].waitForExistence(timeout: 2) { app.alerts.buttons["Not Now"].tap() }
        XCTAssertTrue(addButton.waitForNonExistence(timeout: 5))
        let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        card.tap()
        let stop = app.buttons["Stop"]
        XCTAssertFalse(stop.exists)
        XCTAssertTrue(stop.waitForExistence(timeout: 40), "a Stop shows on the ringing sequence's own screen")
        XCTAssertTrue(app.staticTexts["Quiet next"].firstMatch.exists, "the screen has moved on to the next phase")
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Sequence ringing on its own screen"; shot.lifetime = .keepAlways; add(shot)
        stop.tap()
        XCTAssertTrue(stop.waitForNonExistence(timeout: 5))
        #else
        throw XCTSkip("In-app ring needs AlarmKit off (simulator)")
        #endif
    }

    /// Glass Room stage 1: the 1 s tick lives above the tabs, so a timer that ends while
    /// History is in front still rings in-app (AlarmKit is off on the simulator) and its
    /// banner's Stop shows there, over the tab bar.
    @MainActor
    func testATimerEndingWhileHistoryShowsStillRings() throws {
        #if targetEnvironment(simulator)
        let app = XCUIApplication()
        let id = UUID().uuidString
        let label = "Tab tick \(id.prefix(4))"
        var share = URLComponents(string: "https://mirrornotes.org/timer")!
        share.queryItems = [
            URLQueryItem(name: "id", value: id), URLQueryItem(name: "label", value: label),
            URLQueryItem(name: "end", value: String(Date().addingTimeInterval(40).timeIntervalSince1970)),
            URLQueryItem(name: "dur", value: "45"), URLQueryItem(name: "kind", value: "timer"),
            URLQueryItem(name: "vib", value: "0")
        ]
        widgetTestURL = try XCTUnwrap(URL(string: "sharedtimer://timer/" + id))
        app.open(try XCTUnwrap(share.url))
        let addButton = app.buttons["Add to My Timers"]
        XCTAssertTrue(addButton.waitForExistence(timeout: 10))
        addButton.tap()
        if app.alerts.buttons["Not Now"].waitForExistence(timeout: 2) { app.alerts.buttons["Not Now"].tap() }
        // The Add sheet's Not Now sits at the tab bar's height: a History tap made while
        // the sheet slides away landed on it, and the timer was never stored.
        XCTAssertTrue(addButton.waitForNonExistence(timeout: 5))
        XCTAssertTrue(openHistory(app))
        let stop = app.buttons["Stop"]
        // Still running when it reached History, so the ring below comes from a tick there.
        XCTAssertFalse(stop.exists)
        XCTAssertTrue(stop.waitForExistence(timeout: 50), "the banner's Stop shows on History")
        // iPad portrait keeps the sidebar hidden: the column's title says which tab shows.
        if UIDevice.current.userInterfaceIdiom == .phone {
            XCTAssertTrue(tab(app, "history").isSelected)
        } else {
            XCTAssertTrue(app.navigationBars["History"].exists)
        }
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Time's up over History"; shot.lifetime = .keepAlways; add(shot)
        stop.tap()
        // Don't leave the fixture in History: Stats' top names fill up with test runs.
        let row = app.staticTexts[label].firstMatch
        if row.waitForExistence(timeout: 5) {
            row.swipeLeft()
            let forget = app.buttons["Forget"].firstMatch
            if forget.waitForExistence(timeout: 3) { forget.tap() }
        }
        closeHistory(app)
        #endif
    }

    /// Removing a timer shared with you leaves its share once Undo is over, so the toast
    /// says getting it back later goes through the owner (owner's pick A, 2026-12-17).
    /// Undo is tapped, so nothing is left; a timer of your own keeps the one-line toast.
    @MainActor
    func testRemovingASharedTimerSaysTheOwnerLetsYouBack() throws {
        #if targetEnvironment(simulator)
        let app = XCUIApplication()
        let id = UUID().uuidString
        let label = "Leave UI \(id.prefix(4))"
        var share = URLComponents(string: "https://mirrornotes.org/timer")!
        share.queryItems = [
            URLQueryItem(name: "id", value: id), URLQueryItem(name: "label", value: label),
            URLQueryItem(name: "end", value: String(Date().addingTimeInterval(3600).timeIntervalSince1970)),
            URLQueryItem(name: "dur", value: "3600"), URLQueryItem(name: "kind", value: "timer"),
            URLQueryItem(name: "alarm", value: "0"), URLQueryItem(name: "vib", value: "0")
        ]
        app.launch()
        app.open(try XCTUnwrap(share.url))
        let addButton = app.buttons["Add to My Timers"]
        XCTAssertTrue(addButton.waitForExistence(timeout: 10))
        addButton.tap()
        if app.alerts.buttons["Not Now"].waitForExistence(timeout: 2) { app.alerts.buttons["Not Now"].tap() }
        app.terminate()
        app.launchArguments = ["-SeedJoined", id]
        app.launch()
        let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        card.swipeLeft()
        let remove = app.buttons["Remove from My Timers"].firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        remove.tap()
        XCTAssertTrue(app.staticTexts["To get it back later, ask the owner."].waitForExistence(timeout: 3))
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Leave toast"; shot.lifetime = .keepAlways; add(shot)
        app.buttons["Undo"].firstMatch.tap()
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        // Clean up as a timer of your own: one-line toast.
        app.terminate()
        app.launchArguments = []
        app.launch()
        let mine = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
        XCTAssertTrue(mine.waitForExistence(timeout: 10))
        mine.swipeLeft()
        // The seeded participant link is still there; drop it by removing once more.
        let again = app.buttons["Remove from My Timers"].firstMatch.exists ? app.buttons["Remove from My Timers"].firstMatch : app.buttons["Delete"].firstMatch
        XCTAssertTrue(again.waitForExistence(timeout: 5))
        again.tap()
        #endif
    }

    /// F11 (owner's call 2026-12-17): Undo of leaving a shared timer the owner deleted
    /// meanwhile says so and brings nothing back.
    @MainActor
    func testUndoAfterTheOwnerDeletedItSaysSo() throws {
        #if targetEnvironment(simulator)
        let app = XCUIApplication()
        let id = UUID().uuidString
        let label = "Gone UI \(id.prefix(4))"
        var share = URLComponents(string: "https://mirrornotes.org/timer")!
        share.queryItems = [
            URLQueryItem(name: "id", value: id), URLQueryItem(name: "label", value: label),
            URLQueryItem(name: "end", value: String(Date().addingTimeInterval(3600).timeIntervalSince1970)),
            URLQueryItem(name: "dur", value: "3600"), URLQueryItem(name: "kind", value: "timer"),
            URLQueryItem(name: "alarm", value: "0"), URLQueryItem(name: "vib", value: "0")
        ]
        app.launch()
        app.open(try XCTUnwrap(share.url))
        let addButton = app.buttons["Add to My Timers"]
        XCTAssertTrue(addButton.waitForExistence(timeout: 10))
        addButton.tap()
        if app.alerts.buttons["Not Now"].waitForExistence(timeout: 2) { app.alerts.buttons["Not Now"].tap() }
        app.terminate()
        app.launchArguments = ["-SeedJoined", id, "-OwnerDeletesDuringUndo"]
        app.launch()
        let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        card.swipeLeft()
        let remove = app.buttons["Remove from My Timers"].firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        remove.tap()
        let undo = app.buttons["Undo"].firstMatch
        XCTAssertTrue(undo.waitForExistence(timeout: 3))
        undo.tap()
        XCTAssertTrue(app.staticTexts["“\(label)” was deleted by the owner."].waitForExistence(timeout: 3))
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Owner deleted toast"; shot.lifetime = .keepAlways; add(shot)
        XCTAssertFalse(card.waitForExistence(timeout: 2), "Undo brought back a copy of a timer its owner deleted")
        #endif
    }

    @MainActor
    func testFinishedTimerAppearsInHistoryWithRunAgain() throws {
        let app = XCUIApplication()
        let id = UUID().uuidString
        let label = "History UI \(id.prefix(4))"
        var share = URLComponents(string: "https://lokii49.github.io/sharedTimer/t.html")!
        // A week long, so it leads Stats' "By name" (top names only), whatever runs
        // other tests left in this week's History.
        share.queryItems = [
            URLQueryItem(name: "id", value: id), URLQueryItem(name: "label", value: label),
            URLQueryItem(name: "end", value: String(Date().addingTimeInterval(-30).timeIntervalSince1970)),
            URLQueryItem(name: "dur", value: "604800"), URLQueryItem(name: "kind", value: "timer"),
            URLQueryItem(name: "alarm", value: "0"), URLQueryItem(name: "vib", value: "0")
        ]
        widgetTestURL = try XCTUnwrap(URL(string: "sharedtimer://timer/" + id))
        app.open(try XCTUnwrap(share.url))
        let addButton = app.buttons["Add to My Timers"]
        XCTAssertTrue(addButton.waitForExistence(timeout: 10))
        addButton.tap()
        if app.alerts.buttons["Not Now"].exists { app.alerts.buttons["Not Now"].tap() }
        XCTAssertTrue(openHistory(app))
        XCTAssertTrue(app.staticTexts[label].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Run again"].firstMatch.exists)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "History"
        shot.lifetime = .keepAlways
        add(shot)
        // N4: Stats opens from History, shows the run's name and offers Export.
        let stats = app.segmentedControls.buttons["Stats"]
        XCTAssertTrue(stats.waitForExistence(timeout: 5))
        stats.tap()
        // Section titles are drawn upper-case (skyLabel).
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label ==[c] 'By name'")).firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts[label].exists)
        XCTAssertTrue(app.buttons["exportButton"].exists)
        let statsShot = XCTAttachment(screenshot: app.screenshot())
        statsShot.name = "Stats"
        statsShot.lifetime = .keepAlways
        add(statsShot)
        app.segmentedControls.buttons["List"].tap()   // back to the list (G5's List / Stats switch)
        XCTAssertTrue(app.staticTexts[label].waitForExistence(timeout: 5))
        // Don't leave the fixture in the device's real History.
        app.staticTexts[label].firstMatch.swipeLeft()
        // (The label itself stays visible in the timer list behind the sheet.)
        let forget = app.buttons["Forget"].firstMatch
        XCTAssertTrue(forget.waitForExistence(timeout: 3))
        forget.tap()
        closeHistory(app)
    }

    @MainActor
    func testSettingsPicksAToneAndShowsAbout() throws {
        let app = XCUIApplication()
        app.launch()
        let settings = app.buttons["settingsButton"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        let nameField = app.textFields["nameRow"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 5))
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Settings"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        // The name is edited in place and kept on Done (the phone's own name is put back).
        let originalName = (nameField.value as? String).flatMap { $0 == nameField.placeholderValue ? nil : $0 } ?? ""
        func setName(_ text: String) {
            nameField.tap()
            let current = (nameField.value as? String).flatMap { $0 == nameField.placeholderValue ? nil : $0 } ?? ""
            nameField.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count) + text)
        }
        setName("Robin")
        app.navigationBars.buttons["Done"].firstMatch.tap()  // not the keyboard's done
        settings.tap()
        XCTAssertTrue(nameField.waitForExistence(timeout: 5))
        XCTAssertEqual(nameField.value as? String, "Robin", "the typed name was kept")
        setName(originalName)

        // Alarm Sound is its own screen, like Clock's.
        let soundRow = app.buttons["alarmSoundRow"]
        XCTAssertTrue(soundRow.waitForExistence(timeout: 5))
        soundRow.tap()
        XCTAssertTrue(app.navigationBars["Alarm Sound"].waitForExistence(timeout: 5))
        let tones = ["Classic", "Glass", "Ember", "Dawn", "Chime", "Rise", "Bloom", "Marimba"]
        // Put back whichever tone the phone had (Settings re-arms every alarm with it).
        let original = tones.first { app.buttons[$0].exists && app.buttons[$0].isSelected } ?? "Classic"
        let other = original == "Glass" ? "Ember" : "Glass"
        let pick = app.buttons[other]
        XCTAssertTrue(pick.exists)
        pick.tap()
        XCTAssertTrue(pick.isSelected)
        let soundShot = XCTAttachment(screenshot: app.screenshot()); soundShot.name = "Alarm Sound"; soundShot.lifetime = .keepAlways; add(soundShot)
        app.navigationBars["Alarm Sound"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(soundRow.waitForExistence(timeout: 5))
        XCTAssertTrue(soundRow.label.contains(other), "the row shows the new sound")
        soundRow.tap()
        XCTAssertTrue(app.buttons[original].waitForExistence(timeout: 5))
        app.buttons[original].tap()
        XCTAssertTrue(app.buttons[original].isSelected)
        app.navigationBars["Alarm Sound"].buttons.element(boundBy: 0).tap()

        // About, on the same screen (on iPad's sheet, swipe the Form itself).
        let form = app.collectionViews.element(boundBy: 0)
        var scrolls = 0
        while !app.buttons["Privacy Policy"].exists && !app.staticTexts["Privacy Policy"].exists && scrolls < 6 { form.swipeUp(); scrolls += 1 }
        XCTAssertTrue(app.buttons["Privacy Policy"].exists || app.staticTexts["Privacy Policy"].exists)
        app.navigationBars.buttons["Done"].firstMatch.tap()  // not the keyboard's done
    }

    @MainActor
    func testDetailShareButtonOpensShareSheet() throws {
        // The display-name prompt and share sheet used to hang off the list root, so they
        // never appeared while the detail screen was pushed.
        let app = XCUIApplication()
        let id = UUID().uuidString
        var share = URLComponents(string: "https://mirrornotes.org/timer")!
        share.queryItems = [
            URLQueryItem(name: "id", value: id),
            URLQueryItem(name: "label", value: "Detail Share Test"),
            URLQueryItem(name: "end", value: String(Date().addingTimeInterval(300).timeIntervalSince1970)),
            URLQueryItem(name: "dur", value: "300"),
            URLQueryItem(name: "kind", value: "timer"),
            URLQueryItem(name: "alarm", value: "0"),
            URLQueryItem(name: "vib", value: "0")
        ]
        let link = try XCTUnwrap(URL(string: "sharedtimer://timer/" + id))
        widgetTestURL = link
        app.open(try XCTUnwrap(share.url))
        let addButton = app.buttons["Add to My Timers"]
        XCTAssertTrue(addButton.waitForExistence(timeout: 10))
        addButton.tap()
        if app.alerts.buttons["Not Now"].exists { app.alerts.buttons["Not Now"].tap() }
        app.open(link)
        let shareButton = app.buttons["Share"]
        XCTAssertTrue(shareButton.waitForExistence(timeout: 10))
        shareButton.tap()
        let skipName = app.alerts.buttons["Skip"]
        if skipName.waitForExistence(timeout: 3) { skipName.tap() }
        closeFirstInvite(app)
        XCTAssertTrue(app.buttons["InviteSomeone"].waitForExistence(timeout: 10))
        app.buttons["Done"].tap()
    }

    /// The owner's share sheet (per-person invites). iCloud out of reach (the simulator
    /// has no account): an older share offers its last link, saying what's known about it.
    /// `-SeedPeople` fills People and an older "everyone on the link" share with fixed
    /// answers, for the rows, the Invite sheet and the switch dialog (screenshots).
    @MainActor
    /// Show on Screen: each layout, landscape and portrait, for a multi-day countdown,
    /// a timer under a day, a paused one and one in overtime (screenshots attached).
    func testDisplayModeLayouts() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-DisplayControlsStay"]
        app.launch()
        func importTimer(_ label: String, end: TimeInterval, dur: String, kind: String, paused: String? = nil) throws -> String {
            let id = UUID().uuidString
            var share = URLComponents(string: "https://mirrornotes.org/timer")!
            share.queryItems = [
                URLQueryItem(name: "id", value: id), URLQueryItem(name: "label", value: label),
                URLQueryItem(name: "end", value: String(Date().addingTimeInterval(end).timeIntervalSince1970)),
                URLQueryItem(name: "dur", value: dur), URLQueryItem(name: "kind", value: kind),
                URLQueryItem(name: "alarm", value: "0"), URLQueryItem(name: "vib", value: "0")
            ] + (paused.map { [URLQueryItem(name: "paused", value: $0)] } ?? [])
            app.open(try XCTUnwrap(share.url))
            let add = app.buttons["Add to My Timers"]
            XCTAssertTrue(add.waitForExistence(timeout: 10))
            add.tap()
            if app.alerts.buttons["Not Now"].waitForExistence(timeout: 2) { app.alerts.buttons["Not Now"].tap() }
            return id
        }
        func shot(_ name: String) {
            sleep(1); let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
        }
        var sheetShot = false
        func openDisplay(_ id: String) throws {
            XCUIDevice.shared.orientation = .portrait
            app.open(try XCTUnwrap(URL(string: "sharedtimer://timer/" + id)))
            let shareButton = app.buttons["Share"]
            XCTAssertTrue(shareButton.waitForExistence(timeout: 10))
            shareButton.tap()
            if app.alerts.buttons["Skip"].waitForExistence(timeout: 3) { app.alerts.buttons["Skip"].tap() }
            closeFirstInvite(app)
            let show = app.buttons["ShowOnScreen"]
            XCTAssertTrue(show.waitForExistence(timeout: 10))
            show.tap()
            let start = app.buttons["StartDisplay"]
            if !start.waitForExistence(timeout: 3) || !start.isHittable { app.swipeUp() }
            if !sheetShot {
                shot("Show on Screen · where should it show?")
                let guide = app.buttons["BigScreenGuideLink"]
                if !guide.isHittable { app.swipeUp() }
                guide.tap()
                XCTAssertTrue(app.otherElements["BigScreenGuide"].waitForExistence(timeout: 5) || app.navigationBars["Which Screen?"].waitForExistence(timeout: 2))
                shot("Show on Screen · which screen guide")
                // The guide's Back, not the first bar button (iPad's Show Sidebar).
                let back = app.buttons["BackButton"].firstMatch
                if back.exists { back.tap() } else { app.navigationBars.buttons.element(boundBy: 0).tap() }
                if !start.waitForExistence(timeout: 3) || !start.isHittable { app.swipeDown() }
                // Warn the room (1.0.18): off by default; on shows its two thresholds.
                let warn = app.switches["RoomWarningToggle"]
                if !warn.exists || !warn.isHittable { app.swipeUp() }
                XCTAssertTrue(warn.waitForExistence(timeout: 3))
                // The setting outlives the app: a run stopped between here and the
                // switch-off below left it on (iPad Air 11, 2026-12-28). Start from off.
                if warn.value as? String == "1" {
                    let note = XCTAttachment(string: "Warn the room was left on by an earlier run; switched off first")
                    note.lifetime = .keepAlways; add(note)
                    warn.switches.firstMatch.tap()
                }
                XCTAssertEqual(warn.value as? String, "0", "Warn the room starts off")
                warn.switches.firstMatch.tap()
                XCTAssertTrue(app.buttons["RoomWarningAmber"].waitForExistence(timeout: 3) || app.otherElements["RoomWarningAmber"].exists)
                shot("Show on Screen · warn the room")
                if !start.isHittable { app.swipeDown() }
                sheetShot = true
            }
            start.tap()
            XCTAssertTrue(app.buttons["DisplayDone"].waitForExistence(timeout: 5))
        }
        // With -DisplayControlsStay the controls stay until a tap hides them.
        func tapScreen() { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
        func reveal(_ button: XCUIElement) {
            if !button.waitForExistence(timeout: 1) { tapScreen() }
        }
        // The screen's shape picks the layout: Corner sideways, Portrait upright.
        func turn(_ orientation: UIDeviceOrientation, expect layout: String) {
            XCUIDevice.shared.orientation = orientation
            XCTAssertTrue(app.otherElements["DisplayLayout-" + layout].waitForExistence(timeout: 5), layout)
            if app.buttons["DisplayDone"].exists { tapScreen() }
            XCTAssertTrue(app.buttons["DisplayDone"].waitForNonExistence(timeout: 3))
        }
        func close() {
            reveal(app.buttons["DisplayDone"])
            app.buttons["DisplayDone"].tap()
            XCUIDevice.shared.orientation = .portrait
            if app.buttons["ShowOnScreenClose"].waitForExistence(timeout: 3) { app.buttons["ShowOnScreenClose"].tap() }
            if app.buttons["Done"].firstMatch.waitForExistence(timeout: 3) { app.buttons["Done"].firstMatch.tap() }
        }

        let countdown = try importTimer("Riverside Night Market", end: 99 * 86400 + 7 * 3600, dur: "8640000", kind: "countdown")
        try openDisplay(countdown)
        turn(.landscapeLeft, expect: "corner")
        // The layout's own frame: on the iPad simulator (iOS 27.3) the first window can
        // read 0 × 0 while turned.
        let window = app.otherElements["DisplayLayout-corner"].frame
        XCTAssertGreaterThan(window.width, window.height, "the display turned with the phone")
        shot("Corner · countdown · sideways")
        turn(.portrait, expect: "portrait"); shot("Portrait · countdown · upright")
        close()

        let short = try importTimer("Bake sale ends", end: 3 * 3600 + 125, dur: "14400", kind: "timer")
        try openDisplay(short)
        turn(.landscapeLeft, expect: "corner"); shot("Corner · timer under a day")
        turn(.portrait, expect: "portrait"); shot("Portrait · timer under a day")
        close()

        let paused = try importTimer("Halftime", end: 600, dur: "900", kind: "timer", paused: "421")
        try openDisplay(paused)
        turn(.landscapeLeft, expect: "corner"); shot("Corner · paused")
        turn(.portrait, expect: "portrait"); shot("Portrait · paused")
        close()

        // Warned: 4 minutes left is amber, with the words under the time.
        let pasta = try importTimer("Pasta", end: 240, dur: "600", kind: "timer")
        try openDisplay(pasta)
        turn(.landscapeLeft, expect: "corner")
        XCTAssertTrue(app.staticTexts["5 min left"].waitForExistence(timeout: 3), "the warning's words under the time")
        shot("Corner · warn the room, amber")
        reveal(app.buttons["DisplayDone"])
        app.buttons["DisplayDone"].tap()
        XCUIDevice.shared.orientation = .portrait
        // Back to off, so other runs start from the default.
        let warn = app.switches["RoomWarningToggle"]
        if !warn.waitForExistence(timeout: 3) || !warn.isHittable { app.swipeUp() }
        warn.switches.firstMatch.tap()
        XCTAssertEqual(warn.value as? String, "0")
        if app.buttons["ShowOnScreenClose"].waitForExistence(timeout: 3) { app.buttons["ShowOnScreenClose"].tap() }
        if app.buttons["Done"].firstMatch.waitForExistence(timeout: 3) { app.buttons["Done"].firstMatch.tap() }

        let over = try importTimer("Doors open", end: -95, dur: "600", kind: "timer")
        try openDisplay(over)
        turn(.landscapeLeft, expect: "corner"); shot("Corner · finished, overtime")
        close()

        for id in [countdown, short, paused, pasta, over] {
            app.open(try XCTUnwrap(URL(string: "sharedtimer://timer/" + id)))
            let delete = app.buttons["Delete"]
            // Cleanup only: under load the confirmation's button was found, then gone
            // before the tap (failed the whole test once, 2026-12-15). Tap only what's
            // still there and hittable.
            if delete.waitForExistence(timeout: 5), delete.isHittable {
                delete.tap()
                let confirm = app.buttons["Delete"].firstMatch
                if confirm.waitForExistence(timeout: 2), confirm.isHittable { confirm.tap() }
            }
        }
    }

    /// Picture in Picture (1.0.17): Show on Screen offers "Float over other apps" with a
    /// live preview. The simulator has no PiP, so DEBUG `-ForcePiPRow` shows the row; the
    /// window itself is a device check.
    @MainActor
    func testFloatOverOtherAppsRowShows() throws {
        #if targetEnvironment(simulator)
        let app = XCUIApplication()
        app.launchArguments = ["-ForcePiPRow"]
        app.launch()
        let id = UUID().uuidString
        var share = URLComponents(string: "https://mirrornotes.org/timer")!
        share.queryItems = [
            URLQueryItem(name: "id", value: id), URLQueryItem(name: "label", value: "Float test"),
            URLQueryItem(name: "end", value: String(Date().addingTimeInterval(480).timeIntervalSince1970)),
            URLQueryItem(name: "dur", value: "480"), URLQueryItem(name: "kind", value: "timer"),
            URLQueryItem(name: "alarm", value: "0"), URLQueryItem(name: "vib", value: "0")
        ]
        app.open(try XCTUnwrap(share.url))
        let addButton = app.buttons["Add to My Timers"]
        XCTAssertTrue(addButton.waitForExistence(timeout: 10))
        addButton.tap()
        if app.alerts.buttons["Not Now"].waitForExistence(timeout: 2) { app.alerts.buttons["Not Now"].tap() }
        app.open(try XCTUnwrap(URL(string: "sharedtimer://timer/" + id)))
        let shareButton = app.buttons["Share"]
        XCTAssertTrue(shareButton.waitForExistence(timeout: 10))
        shareButton.tap()
        if app.alerts.buttons["Skip"].waitForExistence(timeout: 3) { app.alerts.buttons["Skip"].tap() }
        closeFirstInvite(app)
        let show = app.buttons["ShowOnScreen"]
        XCTAssertTrue(show.waitForExistence(timeout: 10))
        show.tap()
        let row = app.buttons["PiPChoice"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        if !row.isHittable { app.swipeUp() }
        XCTAssertTrue(row.label.contains("Float over other apps"), row.label)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Show on Screen · Float over other apps"; attachment.lifetime = .keepAlways; add(attachment)
        app.buttons["ShowOnScreenClose"].tap()
        if app.buttons["Done"].firstMatch.waitForExistence(timeout: 2) { app.buttons["Done"].firstMatch.tap() }
        app.open(try XCTUnwrap(URL(string: "sharedtimer://timer/" + id)))
        let delete = app.buttons["Delete"]
        if delete.waitForExistence(timeout: 5), delete.isHittable {
            delete.tap()
            let confirm = app.buttons["Delete"].firstMatch
            if confirm.waitForExistence(timeout: 2), confirm.isHittable { confirm.tap() }
        }
        #else
        throw XCTSkip("Simulator-only")
        #endif
    }

    @MainActor
    func testShareSheetPeopleAndFallbacks() throws {
        #if targetEnvironment(simulator)
        let app = XCUIApplication()
        let id = UUID().uuidString
        var share = URLComponents(string: "https://mirrornotes.org/timer")!
        share.queryItems = [
            URLQueryItem(name: "id", value: id),
            URLQueryItem(name: "label", value: "View Only Test"),
            URLQueryItem(name: "end", value: String(Date().addingTimeInterval(900).timeIntervalSince1970)),
            URLQueryItem(name: "dur", value: "900"),
            URLQueryItem(name: "kind", value: "timer"),
            URLQueryItem(name: "alarm", value: "0"),
            URLQueryItem(name: "vib", value: "0")
        ]
        let link = try XCTUnwrap(URL(string: "sharedtimer://timer/" + id))
        app.open(try XCTUnwrap(share.url))
        let addButton = app.buttons["Add to My Timers"]
        XCTAssertTrue(addButton.waitForExistence(timeout: 10))
        addButton.tap()
        if app.alerts.buttons["Not Now"].waitForExistence(timeout: 2) { app.alerts.buttons["Not Now"].tap() }

        func openShareSheet(seed: String, _ mode: String, extra: [String] = []) {
            app.terminate()
            app.launchArguments = [seed, id, mode] + extra
            app.launch()
            app.open(link)
            let shareButton = app.buttons["Share"]
            XCTAssertTrue(shareButton.waitForExistence(timeout: 10))
            shareButton.tap()
            let skipName = app.alerts.buttons["Skip"]
            if skipName.waitForExistence(timeout: 3) { skipName.tap() }
        }
        func shot(_ name: String) {
            let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
        }

        // An older share last confirmed view only, iCloud unreachable: its last link,
        // saying so — never a copy anyone can change without saying it's a copy.
        openShareSheet(seed: "-SeedShare", "viewonly")
        let failure = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Couldn't reach iCloud")).firstMatch
        XCTAssertTrue(failure.waitForExistence(timeout: 20))
        XCTAssertTrue(app.buttons["Try Again"].exists)
        XCTAssertTrue(app.buttons["Share the Last Link"].exists)
        XCTAssertTrue(app.staticTexts["Last link · only you can change it"].exists)
        XCTAssertFalse(app.buttons["InviteSomeone"].exists)
        shot("Older view-only share, iCloud unreachable")
        app.buttons["Done"].tap()

        openShareSheet(seed: "-SeedShare", "unknown")
        XCTAssertTrue(app.staticTexts["Last link · couldn't check who can change it"].waitForExistence(timeout: 20))
        shot("Older share, permission unknown")
        app.buttons["Done"].tap()

        // People: each person with their own rights.
        openShareSheet(seed: "-SeedPeople", "people")
        XCTAssertTrue(app.staticTexts["Jordan (you)"].waitForExistence(timeout: 10))
        shot("People")
        // In list order: rows below the sheet's edge are built as they scroll in.
        XCTAssertTrue(scrollPeople(app, to: app.staticTexts["For Grandma"]))
        XCTAssertTrue(scrollPeople(app, to: app.staticTexts["Let in · not joined yet"]))
        XCTAssertTrue(scrollPeople(app, to: app.staticTexts["Removed it"]))
        XCTAssertTrue(app.buttons["Invite Again"].exists)
        XCTAssertTrue(scrollPeople(app, to: app.buttons["Let Them View"]))
        XCTAssertTrue(app.buttons["Let Them Change"].exists)
        XCTAssertTrue(app.buttons["Don't Allow"].exists)
        shot("People, requests")
        // In a List, a row whose buttons have no style of their own fires them all on a
        // tap anywhere in the row. Tap the parts of rows that aren't buttons: nothing
        // may happen (no answer sent, no alert, no sheet).
        for text in ["Rita asks to join", "Jo", "Lee", "Removed it", "For Grandma", "Sam"] {
            let element = app.staticTexts[text].firstMatch
            guard scrollPeople(app, to: element) else { XCTFail("\(text) not reachable"); continue }
            element.tap()
            XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 1.5), "a tap on \(text) raised an alert")
            XCTAssertFalse(app.navigationBars["Invite Someone"].exists, "a tap on \(text) opened Invite")
            // A rights or "…" menu opened by the row tap.
            XCTAssertFalse(app.buttons["Cancel Invite"].exists, "a tap on \(text) opened its … menu")
            // The pills speak as "What they can do": "Can change" is a button only in the open menu.
            XCTAssertFalse(app.buttons["Can change"].exists, "a tap on \(text) opened a rights menu")
            XCTAssertTrue(app.staticTexts["Rita asks to join"].exists, "a tap on \(text) answered Rita's request")
        }
        // A fired answer fails here (no iCloud) and says so within its 8 s timeout.
        XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 9), "a row tap sent an answer")
        XCTAssertTrue(scrollPeople(app, to: app.buttons["Stop Sharing"]))
        shot("People, bottom")
        XCTAssertTrue(scrollPeople(app, to: app.buttons["InviteSomeone"]))
        app.buttons["InviteSomeone"].tap()
        XCTAssertTrue(app.textFields["InviteName"].waitForExistence(timeout: 5))
        // Owner's pick 5: the name is a label for the owner only.
        XCTAssertEqual(app.textFields["InviteName"].placeholderValue, "Name (only you see it)")
        XCTAssertTrue(app.buttons["SendInvite"].exists)
        shot("Invite Someone")
        app.buttons["Cancel"].tap()
        app.buttons["Done"].tap()

        // A refusal no retry can fix says why, with no Try Again (owner's pick, 2026-12-17).
        // The refusal is forced by a DEBUG-simulator switch: reaching it for real needs a race.
        openShareSheet(seed: "-SeedPeople", "people", extra: ["-ForceInviteOutcome", "notOwner"])
        XCTAssertTrue(app.staticTexts["Jordan (you)"].waitForExistence(timeout: 10))
        XCTAssertTrue(scrollPeople(app, to: app.buttons["InviteSomeone"]))
        app.buttons["InviteSomeone"].tap()
        XCTAssertTrue(app.buttons["SendInvite"].waitForExistence(timeout: 5))
        app.buttons["SendInvite"].tap()
        let refusal = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Only the timer")).firstMatch
        XCTAssertTrue(refusal.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["SendInvite"].exists)
        // Owner's pick 5: the refusal offers a copy right there.
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "sendCopyInstead").firstMatch.exists)
        shot("Invite refused: not the owner")
        app.buttons["Cancel"].tap()
        app.buttons["Done"].tap()

        // A share from before invites, and its switch.
        openShareSheet(seed: "-SeedPeople", "everyone", extra: ["-ForceInviteOutcome", "off"])
        XCTAssertTrue(app.staticTexts["Everyone on this link"].waitForExistence(timeout: 10))
        let switchButton = app.buttons["Give People Different Rights…"]
        XCTAssertTrue(switchButton.exists)
        shot("Everyone on this link")
        // Cut off at the sheet's bottom edge since Show on Screen joined it (1.0.13): the
        // tap went to its centre, off screen, and nothing opened. isHittable says true for
        // a half-visible button, so scroll until all of it is on screen.
        let screen = app.windows.firstMatch.frame
        for _ in 0..<4 where switchButton.frame.maxY > screen.maxY - 40 {
            // A slow drag from the card up: swipeUp() never moved this sheet.
            let card = app.staticTexts["Everyone on this link"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            card.press(forDuration: 0.1, thenDragTo: card.withOffset(CGVector(dx: 0, dy: -300)))
        }
        XCTAssertLessThan(switchButton.frame.maxY, screen.maxY - 40)
        switchButton.tap()
        XCTAssertTrue(app.alerts["Switch to invites?"].waitForExistence(timeout: 5))
        shot("Switch to invites?")
        app.alerts.buttons["Cancel"].tap()
        app.buttons["Done"].tap()

        // The seeded link makes this "Delete for Everyone" (a confirmation first).
        let delete = app.buttons["Delete"]
        XCTAssertTrue(delete.waitForExistence(timeout: 10))
        delete.tap()
        // The detail button carries the same label (identifier Delete): tap the dialog's.
        let confirm = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier != %@", "Delete for Everyone", "Delete")).firstMatch
        if confirm.waitForExistence(timeout: 3) { confirm.tap() }
        // Gone, not "absent at one instant": waitForExistence returns at once while the
        // detail is still closing (failed once in a full run, 2026-12-20).
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.buttons["Share"])
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 8), .completed, "the deleted timer's detail stayed")
        app.terminate()
        #endif
    }

    /// B23: People's View/Change switch and the detail screen's end line at the largest
    /// text size, in English and in Spanish (24-hour and 12-hour clocks; the 12-hour
    /// "termina a las 10:48 p.m." wraps). Screenshots only show it; the assertions
    /// check the screens came up.
    @MainActor
    func testLargeTextPeopleAndDetailScreenshots() throws {
        #if targetEnvironment(simulator)
        let app = XCUIApplication()
        let id = UUID().uuidString
        // Ends at the next 22:48: wide digits, the longest the end line gets.
        let end = try XCTUnwrap(Calendar.current.nextDate(after: Date().addingTimeInterval(120),
                                                          matching: DateComponents(hour: 22, minute: 48), matchingPolicy: .nextTime))
        var share = URLComponents(string: "https://mirrornotes.org/timer")!
        share.queryItems = [
            URLQueryItem(name: "id", value: id),
            URLQueryItem(name: "label", value: "Large Text People"),
            URLQueryItem(name: "end", value: String(end.timeIntervalSince1970)),
            URLQueryItem(name: "dur", value: String(end.timeIntervalSinceNow.rounded())),
            URLQueryItem(name: "kind", value: "timer"),
            URLQueryItem(name: "alarm", value: "0"),
            URLQueryItem(name: "vib", value: "0")
        ]
        let link = try XCTUnwrap(URL(string: "sharedtimer://timer/" + id))
        app.launch()
        app.open(try XCTUnwrap(share.url))
        let addButton = app.buttons["Add to My Timers"]
        XCTAssertTrue(addButton.waitForExistence(timeout: 10))
        addButton.tap()
        if app.alerts.buttons["Not Now"].waitForExistence(timeout: 2) { app.alerts.buttons["Not Now"].tap() }

        func shot(_ name: String) {
            let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
        }
        // es_US: Spanish with a 12-hour clock ("termina a las 10:48 p.m."), the longest line.
        let passes: [(language: String, locale: String, shareLabel: String?)] = [("en", "en_US", "Share"), ("es", "es_ES", "Compartir"), ("es", "es_US", nil)]
        for (language, locale, shareLabel) in passes {
            app.terminate()
            app.launchArguments = ["-SeedPeople", id, "people", "-AppleLanguages", "(\(language))", "-AppleLocale", locale,
                                   "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
            app.launch()
            app.open(link)
            XCTAssertTrue(app.buttons["Delete"].waitForExistence(timeout: 10))
            shot("Detail, largest text, \(locale)")
            guard let shareLabel else { continue }
            let shareButton = app.buttons[shareLabel]
            XCTAssertTrue(shareButton.waitForExistence(timeout: 5))
            shareButton.tap()
            let nameAlert = app.alerts.firstMatch
            if nameAlert.waitForExistence(timeout: 3) {
                nameAlert.buttons.matching(NSPredicate(format: "label IN %@", ["Skip", "Omitir"])).firstMatch.tap()
            }
            let sam = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "Sam")).firstMatch
            XCTAssertTrue(sam.waitForExistence(timeout: 10))
            shot("People, largest text, \(locale)")
            app.swipeUp()
            shot("People, largest text, \(locale), scrolled")
            app.swipeUp()
            shot("People, largest text, \(locale), scrolled more")
        }

        // The seeded link makes this "Delete for Everyone" (a confirmation first).
        app.terminate()
        app.launchArguments = []
        app.launch()
        app.open(link)
        let delete = app.buttons["Delete"]
        XCTAssertTrue(delete.waitForExistence(timeout: 10))
        if !delete.isHittable { app.swipeUp() }
        delete.tap()
        let confirm = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier != %@", "Delete for Everyone", "Delete")).firstMatch
        if confirm.waitForExistence(timeout: 3) { confirm.tap() }
        app.terminate()
        #endif
    }

    /// A friend's link opened while a detail screen is pushed must still offer the timer:
    /// the Add sheet hung off the list root inside the NavigationStack and never appeared
    /// there (1.0.9 moved it outside the stack, like the share sheet).
    @MainActor
    func testIncomingLinkOffersTheTimerWhileADetailScreenIsOpen() throws {
        let app = XCUIApplication()
        func shareURL(_ id: String, _ label: String) throws -> URL {
            var share = URLComponents(string: "https://mirrornotes.org/timer")!
            share.queryItems = [
                URLQueryItem(name: "id", value: id),
                URLQueryItem(name: "label", value: label),
                URLQueryItem(name: "end", value: String(Date().addingTimeInterval(300).timeIntervalSince1970)),
                URLQueryItem(name: "dur", value: "300"),
                URLQueryItem(name: "kind", value: "timer"),
                URLQueryItem(name: "alarm", value: "0"),
                URLQueryItem(name: "vib", value: "0")
            ]
            return try XCTUnwrap(share.url)
        }
        let id = UUID().uuidString
        let link = try XCTUnwrap(URL(string: "sharedtimer://timer/" + id))
        widgetTestURL = link
        app.open(try shareURL(id, "Pushed Detail Test"))
        let addButton = app.buttons["Add to My Timers"]
        XCTAssertTrue(addButton.waitForExistence(timeout: 10))
        addButton.tap()
        if app.alerts.buttons["Not Now"].exists { app.alerts.buttons["Not Now"].tap() }
        app.open(link)
        XCTAssertTrue(app.buttons["Share"].waitForExistence(timeout: 10))  // the detail screen is up
        // Opened by the system into the running app: XCUITest's `app.open` relaunches it,
        // so the detail screen was gone and this only ever tested a cold launch.
        var second = URLComponents(url: try shareURL(UUID().uuidString, "Second Link Test"), resolvingAgainstBaseURL: false)!
        second.scheme = "sharedtimer"; second.host = "share"; second.path = ""
        XCUIDevice.shared.system.open(try XCTUnwrap(second.url))
        XCTAssertTrue(app.buttons["Add to My Timers"].waitForExistence(timeout: 10), "the offer must appear over the detail screen")
        XCTAssertTrue(app.buttons["Share"].exists, "the detail screen was closed for the offer")
        app.buttons["Not Now"].firstMatch.tap()
    }

    /// A widget tap for another timer while a detail screen is open must show that timer
    /// (owner, 2026-12-18): the path went [A] → [B], but iPhone's destination kept the
    /// same view, and TimerDetailView's own @State copy of A stayed on screen.
    @MainActor
    func testWidgetLinkReplacesAnOpenDetailScreen() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("iPhone's pushed detail") }
        let app = XCUIApplication()
        func shareURL(_ id: String, _ label: String, seconds: TimeInterval) throws -> URL {
            var share = URLComponents(string: "https://mirrornotes.org/timer")!
            share.queryItems = [
                URLQueryItem(name: "id", value: id),
                URLQueryItem(name: "label", value: label),
                URLQueryItem(name: "end", value: String(Date().addingTimeInterval(seconds).timeIntervalSince1970)),
                URLQueryItem(name: "dur", value: String(Int(seconds))),
                URLQueryItem(name: "kind", value: "timer"),
                URLQueryItem(name: "alarm", value: "0"),
                URLQueryItem(name: "vib", value: "0")
            ]
            return try XCTUnwrap(share.url)
        }
        func add(_ url: URL) {
            app.open(url)
            let addButton = app.buttons["Add to My Timers"]
            XCTAssertTrue(addButton.waitForExistence(timeout: 10))
            addButton.tap()
            if app.alerts.buttons["Not Now"].waitForExistence(timeout: 1) { app.alerts.buttons["Not Now"].tap() }
        }
        let suffix = UUID().uuidString.prefix(4)
        let finishedID = UUID().uuidString, liveID = UUID().uuidString
        let finishedLabel = "Swap Done \(suffix)", liveLabel = "Swap Live \(suffix)"
        let finishedLink = try XCTUnwrap(URL(string: "sharedtimer://timer/" + finishedID))
        let liveLink = try XCTUnwrap(URL(string: "sharedtimer://timer/" + liveID))
        widgetTestURL = liveLink
        add(try shareURL(liveID, liveLabel, seconds: 600))
        add(try shareURL(finishedID, finishedLabel, seconds: 4))
        sleep(5)  // the second one has finished

        app.open(finishedLink)
        XCTAssertTrue(app.staticTexts[finishedLabel].waitForExistence(timeout: 10), "the finished timer's screen is up")
        // Opened by the system into the running app, as a widget tap is.
        XCUIDevice.shared.system.open(liveLink)
        XCTAssertTrue(app.staticTexts[liveLabel].waitForExistence(timeout: 10), "the widget's timer is shown")
        XCTAssertFalse(app.staticTexts[finishedLabel].exists, "the finished timer's screen stayed")
        XCTAssertTrue(app.buttons["Pause"].exists, "the live timer's controls are shown")

        // Remove the finished one here; tearDown removes the live one.
        app.open(finishedLink)
        let delete = app.buttons["Delete"]
        if delete.waitForExistence(timeout: 5) { delete.tap() }
    }

    /// iPad: the detail column sits beside the list and keeps its own copy. A Pause from
    /// the list's swipe must reach it — before 1.0.8 the column kept showing the timer
    /// running, and its +1:00 saved that running copy back, silently un-pausing it.
    @MainActor
    func testIPadDetailFollowsAListPauseAndKeepsItOnExtend() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("iPad split view only") }
        let app = XCUIApplication()
        let id = UUID().uuidString
        let label = "iPad Sync \(id.prefix(4))"
        var share = URLComponents(string: "https://lokii49.github.io/sharedTimer/t.html")!
        share.queryItems = [
            URLQueryItem(name: "id", value: id), URLQueryItem(name: "label", value: label),
            URLQueryItem(name: "end", value: String(Date().addingTimeInterval(3600).timeIntervalSince1970)),
            URLQueryItem(name: "dur", value: "3600"), URLQueryItem(name: "kind", value: "timer"),
            URLQueryItem(name: "alarm", value: "0"), URLQueryItem(name: "vib", value: "0")
        ]
        let link = try XCTUnwrap(URL(string: "sharedtimer://timer/" + id))
        widgetTestURL = link
        app.open(try XCTUnwrap(share.url))
        let addButton = app.buttons["Add to My Timers"]
        XCTAssertTrue(addButton.waitForExistence(timeout: 10))
        addButton.tap()
        if app.alerts.buttons["Not Now"].exists { app.alerts.buttons["Not Now"].tap() }
        app.open(link)  // selects it: the detail column shows this timer
        XCTAssertTrue(app.buttons["+1:00"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Pause"].exists)

        let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        card.swipeRight()
        let swipePause = app.collectionViews.buttons["Pause"].firstMatch
        XCTAssertTrue(swipePause.waitForExistence(timeout: 5))
        swipePause.tap()

        // The detail column follows the list…
        XCTAssertTrue(app.buttons["Resume"].waitForExistence(timeout: 5))
        // …and its +1:00 extends the paused timer instead of un-pausing it.
        app.buttons["+1:00"].tap()
        XCTAssertTrue(app.buttons["Resume"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Pause"].exists)
    }

    @MainActor
    func testWidgetLinkOpensStoredTimerAndDoesNotRecreateAfterDeletion() throws {
        let app = XCUIApplication()
        let id = UUID().uuidString
        let label = "Widget Link Test"
        var share = URLComponents(string: "https://lokii49.github.io/sharedTimer/t.html")!
        share.queryItems = [
            URLQueryItem(name: "id", value: id),
            URLQueryItem(name: "label", value: label),
            URLQueryItem(name: "end", value: String(Date().addingTimeInterval(300).timeIntervalSince1970)),
            URLQueryItem(name: "dur", value: "300"),
            URLQueryItem(name: "kind", value: "timer"),
            URLQueryItem(name: "alarm", value: "0"),
            URLQueryItem(name: "vib", value: "0")
        ]
        let link = try XCTUnwrap(URL(string: "sharedtimer://timer/" + id))
        widgetTestURL = link
        app.open(try XCTUnwrap(share.url))
        let addButton = app.buttons["Add to My Timers"]
        XCTAssertTrue(addButton.waitForExistence(timeout: 10))
        addButton.tap()
        if app.alerts.buttons["Not Now"].exists { app.alerts.buttons["Not Now"].tap() }
        app.open(link)
        let delete = app.buttons["Delete"]
        XCTAssertTrue(delete.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts[label].firstMatch.exists)
        XCTAssertTrue(app.buttons["+1:00"].exists)
        XCTAssertFalse(app.buttons["Add to My Timers"].exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Widget link opens current timer"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        delete.tap()
        widgetTestURL = nil
        app.open(link)
        XCTAssertTrue(app.staticTexts["Timer unavailable"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Add to My Timers"].exists)
    }

    /// N1: the voice button turns spoken cues on (and keeps the screen awake) for a
    /// running sequence, and off again.
    @MainActor
    func testVoiceCuesTurnOnWithTheScreenAwake() throws {
        let app = XCUIApplication()
        let id = UUID().uuidString
        let phases: [[String: Any]] = [
            ["label": "Voice Work", "kind": "timer", "duration": 300, "alarmEnabled": false, "vibrationEnabled": false],
            ["label": "Voice Rest", "kind": "timer", "duration": 60, "alarmEnabled": false, "vibrationEnabled": false]
        ]
        let envelope: [String: Any] = ["version": 1, "sequence": ["phases": phases, "loopCount": 2, "phaseIndex": 0, "loopIndex": 0]]
        let json = try JSONSerialization.data(withJSONObject: envelope)
        var share = URLComponents(string: "https://mirrornotes.org/timer")!
        share.queryItems = [
            URLQueryItem(name: "id", value: id), URLQueryItem(name: "label", value: "Voice Work"),
            URLQueryItem(name: "end", value: String(Date().addingTimeInterval(300).timeIntervalSince1970)), URLQueryItem(name: "dur", value: "300"),
            URLQueryItem(name: "kind", value: "timer"), URLQueryItem(name: "alarm", value: "0"), URLQueryItem(name: "vib", value: "0"),
            URLQueryItem(name: "seq", value: String(data: json, encoding: .utf8))
        ]
        widgetTestURL = try XCTUnwrap(URL(string: "sharedtimer://timer/" + id))
        app.open(try XCTUnwrap(share.url))
        let addButton = app.buttons["Add to My Timers"]
        XCTAssertTrue(addButton.waitForExistence(timeout: 10))
        addButton.tap()
        if app.alerts.buttons["Not Now"].exists { app.alerts.buttons["Not Now"].tap() }
        app.open(try XCTUnwrap(widgetTestURL))
        let voice = app.buttons["voiceCueButton"]
        XCTAssertTrue(voice.waitForExistence(timeout: 10))
        XCTAssertEqual(voice.value as? String, "Off")
        voice.tap()
        XCTAssertEqual(voice.value as? String, "On")
        // The voice keeps the screen on.
        XCTAssertEqual(app.buttons["Keep Screen On"].value as? String, "On")
        sleep(3)   // a few ticks with the voice on
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Voice on"
        shot.lifetime = .keepAlways
        add(shot)
        voice.tap()   // off again, so the pattern isn't left talking
        XCTAssertEqual(voice.value as? String, "Off")
    }

    @MainActor
    func testSharedScheduledSequenceCanStartPauseAndResume() throws {
        let app = XCUIApplication()
        let id = UUID().uuidString
        let label = "Shared Sequence UI"
        let phases: [[String: Any]] = [
            ["label": label, "kind": "timer", "duration": 300, "alarmEnabled": false, "vibrationEnabled": false],
            ["label": "Rest", "kind": "timer", "duration": 60, "alarmEnabled": false, "vibrationEnabled": false]
        ]
        let envelope: [String: Any] = ["version": 1, "sequence": ["phases": phases, "loopCount": 2, "phaseIndex": 0, "loopIndex": 0]]
        let json = try JSONSerialization.data(withJSONObject: envelope)
        let start = Date().addingTimeInterval(3600).timeIntervalSince1970
        var share = URLComponents(string: "https://lokii49.github.io/sharedTimer/t.html")!
        share.queryItems = [
            URLQueryItem(name: "id", value: id), URLQueryItem(name: "label", value: label),
            URLQueryItem(name: "end", value: String(start + 300)), URLQueryItem(name: "dur", value: "300"),
            URLQueryItem(name: "kind", value: "timer"), URLQueryItem(name: "alarm", value: "0"), URLQueryItem(name: "vib", value: "0"),
            URLQueryItem(name: "seq", value: String(data: json, encoding: .utf8)), URLQueryItem(name: "start", value: String(start))
        ]
        let detail = try XCTUnwrap(URL(string: "sharedtimer://timer/" + id))
        widgetTestURL = detail
        app.open(try XCTUnwrap(share.url))
        let addButton = app.buttons["Add to My Timers"]
        XCTAssertTrue(addButton.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Shared sequence from a link"].exists)
        addButton.tap()
        if app.alerts.buttons["Not Now"].exists { app.alerts.buttons["Not Now"].tap() }
        app.open(detail)
        XCTAssertTrue(app.buttons["Start Now"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Pause"].exists)
        XCTAssertTrue(app.buttons["Share"].exists)
        // 1.0.14 D4 B: the plan strip and when the run ends; quiet phases, so no
        // "alarms are set" line.
        XCTAssertTrue(app.otherElements["Each loop"].exists || app.staticTexts["Each loop"].exists || app.images["Each loop"].exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Ends '")).firstMatch.exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Its alarms are set'")).firstMatch.exists)
        app.buttons["Start Now"].tap()
        XCTAssertTrue(app.staticTexts["Phase 1 of 2 · Loop 1 of 2"].waitForExistence(timeout: 5))
        app.buttons["Pause"].tap()
        XCTAssertTrue(app.buttons["Resume"].waitForExistence(timeout: 5))
        app.buttons["+1:00"].tap()
        XCTAssertTrue(app.buttons["Resume"].exists)
        app.buttons["Resume"].tap()
        XCTAssertTrue(app.buttons["Pause"].waitForExistence(timeout: 5))
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Shared sequence recipient controls"
        attachment.lifetime = .keepAlways
        add(attachment)
        app.buttons["Delete"].tap()
        widgetTestURL = nil
    }

    /// 1.0.14 D4 B: a scheduled sequence's detail screen (plan strip, end time) at the
    /// default size, the largest text size and over a photo; Delete stays reachable.
    @MainActor
    func testScheduledSequenceLook() throws {
        let id = UUID().uuidString
        let phases: [[String: Any]] = [
            ["label": "Warm-up", "kind": "timer", "duration": 600, "alarmEnabled": false, "vibrationEnabled": false],
            ["label": "Run", "kind": "timer", "duration": 1200, "alarmEnabled": false, "vibrationEnabled": false],
            ["label": "Walk", "kind": "timer", "duration": 300, "alarmEnabled": false, "vibrationEnabled": false]
        ]
        let envelope: [String: Any] = ["version": 1, "sequence": ["phases": phases, "loopCount": 2, "phaseIndex": 0, "loopIndex": 0]]
        let json = try JSONSerialization.data(withJSONObject: envelope)
        let start = Date().addingTimeInterval(2 * 86400).timeIntervalSince1970
        var share = URLComponents(string: "https://mirrornotes.org/timer")!
        share.queryItems = [
            URLQueryItem(name: "id", value: id), URLQueryItem(name: "label", value: "Warm-up"),
            URLQueryItem(name: "end", value: String(start + 600)), URLQueryItem(name: "dur", value: "600"),
            URLQueryItem(name: "kind", value: "timer"), URLQueryItem(name: "alarm", value: "0"), URLQueryItem(name: "vib", value: "0"),
            URLQueryItem(name: "seq", value: String(data: json, encoding: .utf8)), URLQueryItem(name: "start", value: String(start))
        ]
        let detail = try XCTUnwrap(URL(string: "sharedtimer://timer/" + id))
        widgetTestURL = detail
        for (name, arguments) in [("default", [String]()),
                                  ("largest text", ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]),
                                  ("photo", ["-SeedPhoto", id])] {
            let app = XCUIApplication()
            app.launchArguments += arguments
            app.launch()
            if name == "default" {
                app.open(try XCTUnwrap(share.url))
                let addButton = app.buttons["Add to My Timers"]
                XCTAssertTrue(addButton.waitForExistence(timeout: 10))
                addButton.tap()
                if app.alerts.buttons["Not Now"].waitForExistence(timeout: 2) { app.alerts.buttons["Not Now"].tap() }
            }
            app.open(detail)
            XCTAssertTrue(app.buttons["Start Now"].waitForExistence(timeout: 10), name)
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Ends '")).firstMatch.exists, name)
            // A fresh simulator asks for notifications over the screen being shot.
            let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow"]
            if allow.waitForExistence(timeout: 2) { allow.tap() }
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "Scheduled sequence · \(name)"
            shot.lifetime = .keepAlways
            add(shot)
            if name == "largest text" {
                let delete = app.buttons["Delete"]
                for _ in 0..<6 where !delete.isHittable { app.swipeUp() }
                XCTAssertTrue(delete.isHittable)
            }
            app.terminate()
        }
    }

    @MainActor
    /// N3: the round "−" beside +1:00 takes a minute off (the end time moves back).
    func testRemoveMinuteShortensATimer() throws {
        let app = XCUIApplication()
        let id = UUID().uuidString
        var share = URLComponents(string: "https://mirrornotes.org/timer")!
        share.queryItems = [
            URLQueryItem(name: "id", value: id), URLQueryItem(name: "label", value: "Remove minute test"),
            URLQueryItem(name: "end", value: String(Date().addingTimeInterval(600).timeIntervalSince1970)),
            URLQueryItem(name: "dur", value: "600"), URLQueryItem(name: "kind", value: "timer"),
            URLQueryItem(name: "alarm", value: "0"), URLQueryItem(name: "vib", value: "0")
        ]
        widgetTestURL = try XCTUnwrap(URL(string: "sharedtimer://timer/" + id))
        app.open(try XCTUnwrap(share.url))
        let addButton = app.buttons["Add to My Timers"]
        XCTAssertTrue(addButton.waitForExistence(timeout: 10))
        addButton.tap()
        if app.alerts.buttons["Not Now"].exists { app.alerts.buttons["Not Now"].tap() }
        app.open(try XCTUnwrap(widgetTestURL))
        let minus = app.buttons["-1:00"]
        XCTAssertTrue(minus.waitForExistence(timeout: 10))
        let endsBefore = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'ends at'")).firstMatch.label
        minus.tap()
        let endsAfter = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'ends at'")).firstMatch
        XCTAssertTrue(endsAfter.waitForExistence(timeout: 5))
        XCTAssertNotEqual(endsAfter.label, endsBefore, "the end time moves back a minute")
    }

    /// N5: tag a timer and give it a note from its screen, filter the list by the tag
    /// (the other timer drops out and is counted), then clear the filter. Cleans up the
    /// second timer and the tag itself; teardown deletes the first.
    @MainActor
    func testTagFilterAndNote() throws {
        let app = XCUIApplication()
        func importTimer(_ label: String) throws -> String {
            let id = UUID().uuidString
            var share = URLComponents(string: "https://mirrornotes.org/timer")!
            share.queryItems = [
                URLQueryItem(name: "id", value: id), URLQueryItem(name: "label", value: label),
                URLQueryItem(name: "end", value: String(Date().addingTimeInterval(900).timeIntervalSince1970)),
                URLQueryItem(name: "dur", value: "900"), URLQueryItem(name: "kind", value: "timer"),
                URLQueryItem(name: "alarm", value: "0"), URLQueryItem(name: "vib", value: "0")
            ]
            app.open(try XCTUnwrap(share.url))
            let add = app.buttons["Add to My Timers"]
            XCTAssertTrue(add.waitForExistence(timeout: 10))
            add.tap()
            if app.alerts.buttons["Not Now"].waitForExistence(timeout: 2) { app.alerts.buttons["Not Now"].tap() }
            return id
        }
        let tagged = try importTimer("Tag test A")
        widgetTestURL = try XCTUnwrap(URL(string: "sharedtimer://timer/" + tagged))
        let other = try importTimer("Tag test B")
        let tagName = "UITag\(Int(Date().timeIntervalSince1970) % 100_000)"

        // On the timer's screen: a new tag, then a note.
        app.open(try XCTUnwrap(widgetTestURL))
        let tagsMenu = app.buttons["tagsMenu"]
        XCTAssertTrue(tagsMenu.waitForExistence(timeout: 10))
        tagsMenu.tap()
        let newTag = app.buttons["New Tag…"].firstMatch
        XCTAssertTrue(newTag.waitForExistence(timeout: 5))
        newTag.waitForHittable(timeout: 3)
        newTag.tap()
        let nameField = app.alerts.textFields.firstMatch
        XCTAssertTrue(nameField.waitForExistence(timeout: 5))
        nameField.typeText(tagName)
        app.alerts.buttons["Add"].tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", tagName)).firstMatch.waitForExistence(timeout: 5))
        app.buttons["addNoteButton"].tap()
        let editor = app.textViews["noteEditor"].exists ? app.textViews["noteEditor"] : app.textFields["noteEditor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.typeText("Turn at half time")
        app.navigationBars.buttons["Save"].tap()
        XCTAssertTrue(app.buttons["noteBox"].waitForExistence(timeout: 5))
        let detailShot = XCTAttachment(screenshot: app.screenshot()); detailShot.name = "Tags detail"; detailShot.lifetime = .keepAlways; add(detailShot)

        // The list, filtered by the tag: A shows, B is counted under "other tags".
        // iPhone: back to the list. iPad: the list is already beside the detail.
        // iPad (G13): the tags are in the sidebar.
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        if isPad { revealSidebarIfNeeded(app) }
        let chip = isPad ? sidebarRow(app, "sidebarTag-" + tagName) : app.scrollViews["tagFilterBar"].buttons[tagName]
        if !isPad, !chip.waitForExistence(timeout: 2) { app.navigationBars.buttons.element(boundBy: 0).tap() }
        XCTAssertTrue(chip.waitForExistence(timeout: 5))
        // In-app header D: the line under Mine's title counts every running timer…
        let status = app.descendants(matching: .any)["mineStatusLine"]
        XCTAssertTrue(status.waitForExistence(timeout: 5), "Mine's status line is missing")
        XCTAssertTrue(status.label.contains("running"), status.label)
        chip.tap()
        // …and with a tag filter on, only the timers shown (owner's "Go with 1").
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'mineStatusLine' AND label BEGINSWITH '1 running · Tag test A ends'")).firstMatch.waitForExistence(timeout: 5),
                      app.descendants(matching: .any)["mineStatusLine"].label)
        let otherRow = app.buttons["otherTagsRow"]
        XCTAssertTrue(otherRow.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'Tag test B'")).firstMatch.exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'Tag test A'")).firstMatch.exists)
        let listShot = XCTAttachment(screenshot: app.screenshot()); listShot.name = "Tags list filtered"; listShot.lifetime = .keepAlways; add(listShot)
        otherRow.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'Tag test B'")).firstMatch.waitForExistence(timeout: 5))

        // Clean up: the tag, then the second timer.
        if isPad { revealSidebarIfNeeded(app) }
        chip.press(forDuration: 1.0)
        app.buttons["Delete Tag"].firstMatch.tap()
        let confirm = app.buttons.matching(NSPredicate(format: "label == 'Delete Tag'")).firstMatch
        if confirm.waitForExistence(timeout: 3) { confirm.tap() }
        app.open(try XCTUnwrap(URL(string: "sharedtimer://timer/" + other)))
        let delete = app.buttons["Delete"]
        if delete.waitForExistence(timeout: 5) { delete.tap() }
    }

    /// N6 / N7: make a days-since count (shows "Today", Start Over, delete) and run the
    /// stopwatch (start, lap, pause, reset). Screenshots for review; cleans up after.
    @MainActor
    /// B5 (owner, 2026-12-17): a link opened while a sheet is up (New Timer, then
    /// Settings, attached to another view) waits for it to close, then is offered; what
    /// was typed in New Timer stays. Without the wait, Settings was closed for the offer.
    /// Opened by the system with the app's scheme: XCUITest's `app.open` closes the open
    /// sheet itself before the app sees the link.
    func testLinkArrivingUnderAnOpenSheetIsOffered() throws {
        let app = XCUIApplication()
        app.launch()
        func shot(_ name: String) { let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a) }
        func link(_ id: String) throws -> URL {
            var share = URLComponents(string: "sharedtimer://share")!
            share.queryItems = [
                URLQueryItem(name: "id", value: id),
                URLQueryItem(name: "label", value: "Under A Sheet"),
                URLQueryItem(name: "end", value: String(Date().addingTimeInterval(300).timeIntervalSince1970)),
                URLQueryItem(name: "dur", value: "300"),
                URLQueryItem(name: "kind", value: "timer"),
                URLQueryItem(name: "alarm", value: "0"),
                URLQueryItem(name: "vib", value: "0")
            ]
            return try XCTUnwrap(share.url)
        }
        let id = "b5-\(UUID().uuidString)"
        let addButton = app.buttons["Add to My Timers"]
        let plus = app.buttons["New"]
        XCTAssertTrue(plus.waitForExistence(timeout: 10))
        plus.tap()
        if !app.buttons["New Timer"].waitForExistence(timeout: 3) { plus.tap() }
        app.buttons["New Timer"].tap()
        let cancel = app.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        let field = app.textFields["Label"].firstMatch
        if field.waitForExistence(timeout: 3) { field.tap(); field.typeText("Typed") }
        XCUIDevice.shared.system.open(try link(id))
        XCTAssertFalse(addButton.waitForExistence(timeout: 3), "the link closed New Timer")
        XCTAssertTrue(cancel.exists, "New Timer was closed")
        if field.exists { XCTAssertEqual(field.value as? String, "Typed") }
        shot("Link waits under New Timer")
        cancel.tap()
        XCTAssertTrue(addButton.waitForExistence(timeout: 6), "the link was dropped")
        shot("Link offered after New Timer closed")
        app.buttons["Not Now"].firstMatch.tap()
        XCTAssertTrue(addButton.waitForNonExistence(timeout: 5), "Not Now didn't close the offer")
        sleep(1)

        app.buttons["settingsButton"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5), "Settings didn't open")
        XCUIDevice.shared.system.open(try link(id + "-2"))
        XCTAssertFalse(addButton.waitForExistence(timeout: 3), "the link closed Settings")
        let done = app.buttons["Done"].firstMatch
        XCTAssertTrue(done.exists)
        done.tap()
        XCTAssertTrue(addButton.waitForExistence(timeout: 6), "a link under Settings was dropped")
        shot("Link offered after Settings closed")
        app.buttons["Not Now"].firstMatch.tap()
    }

    func testDaysSinceAndStopwatch() throws {
        let app = XCUIApplication()
        app.launch()
        func shot(_ name: String) { let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a) }
        let plus = app.buttons["New"]
        XCTAssertTrue(plus.waitForExistence(timeout: 10))
        let name = "Since test \(Int(Date().timeIntervalSince1970) % 100_000)"

        plus.tap()
        app.buttons["Days Since…"].tap()
        let label = app.textFields["daysSinceLabel"]
        XCTAssertTrue(label.waitForExistence(timeout: 5))
        label.tap(); label.typeText(name)
        app.buttons["daysSinceStart"].tap()
        let card = app.buttons.matching(NSPredicate(format: "label == %@", name)).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        XCTAssertTrue((card.value as? String ?? "").hasPrefix(String(localized: "Today")))
        shot("Since in list")
        card.tap()
        let startOver = app.buttons["daysSinceStartOver"]
        XCTAssertTrue(startOver.waitForExistence(timeout: 5))
        shot("Since detail")
        app.buttons["Delete"].tap()
        let confirm = app.buttons.matching(NSPredicate(format: "label == 'Delete'")).element(boundBy: 1)
        if confirm.waitForExistence(timeout: 3) { confirm.tap() } else { app.sheets.buttons["Delete"].firstMatch.tap() }
        XCTAssertTrue(card.waitForNonExistence(timeout: 5))

        plus.tap()
        app.buttons["Stopwatch"].tap()
        let startPause = app.buttons["stopwatchStartPause"]
        XCTAssertTrue(startPause.waitForExistence(timeout: 5))
        startPause.tap()
        sleep(2)
        app.buttons["stopwatchLap"].tap()
        sleep(1)
        app.buttons["stopwatchLap"].tap()
        sleep(1)
        startPause.tap()
        shot("Stopwatch paused with laps")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Lap 2'")).firstMatch.exists)
        app.buttons["Close"].tap()
        XCTAssertTrue(app.buttons["stopwatchRow"].waitForExistence(timeout: 5) || app.otherElements["stopwatchRow"].exists)
        shot("Stopwatch in list")
        app.buttons["stopwatchRow"].firstMatch.tap()
        let reset = app.buttons["stopwatchReset"]
        XCTAssertTrue(reset.waitForExistence(timeout: 5))
        reset.tap()
        app.buttons["Close"].tap()
    }

    /// N13: a timer with a bright photo (seeded — the system picker can't be driven):
    /// its card and its screen keep white text readable. Screenshots for review.
    @MainActor
    func testPhotoBackgroundScreens() throws {
        #if targetEnvironment(simulator)
        let app = XCUIApplication()
        let id = UUID().uuidString
        var share = URLComponents(string: "https://mirrornotes.org/timer")!
        share.queryItems = [
            URLQueryItem(name: "id", value: id), URLQueryItem(name: "label", value: "Photo test"),
            URLQueryItem(name: "end", value: String(Date().addingTimeInterval(86_400 * 29).timeIntervalSince1970)),
            URLQueryItem(name: "dur", value: String(86_400 * 30)), URLQueryItem(name: "kind", value: "countdown"),
            URLQueryItem(name: "alarm", value: "0"), URLQueryItem(name: "vib", value: "0")
        ]
        widgetTestURL = try XCTUnwrap(URL(string: "sharedtimer://timer/" + id))
        app.open(try XCTUnwrap(share.url))
        let add = app.buttons["Add to My Timers"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        add.tap()
        if app.alerts.buttons["Not Now"].waitForExistence(timeout: 2) { app.alerts.buttons["Not Now"].tap() }
        app.terminate()
        app.launchArguments = ["-SeedPhoto", id]
        app.launch()
        let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Photo test'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        let list = XCTAttachment(screenshot: app.screenshot()); list.name = "Photo card"; list.lifetime = .keepAlways; self.add(list)
        app.open(try XCTUnwrap(widgetTestURL))
        XCTAssertTrue(app.buttons["Delete"].waitForExistence(timeout: 10))
        let detail = XCTAttachment(screenshot: app.screenshot()); detail.name = "Photo detail"; detail.lifetime = .keepAlways; self.add(detail)
        #endif
    }

    /// History redesign + Stats, on realistic seeded runs (simulator only — the seed
    /// doesn't exist in device builds): screenshots of each screen for review.
    @MainActor
    func testHistoryAndStatsScreens() throws {
        #if targetEnvironment(simulator)
        let app = XCUIApplication()
        app.launchArguments += ["-SeedHistory"] + (ProcessInfo.processInfo.environment["HISTORY_SHOT_ARGS"]?.components(separatedBy: " ") ?? [])
        app.launch()
        func shot(_ name: String) {
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        XCTAssertTrue(openHistory(app))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Pomodoro'")).firstMatch.waitForExistence(timeout: 5))
        shot("History")
        app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Pomodoro'")).firstMatch.tap()
        sleep(1)
        shot("History group")
        // Back by its identifier: with iPad's three columns the first bar button is the sidebar's.
        let back = app.buttons["BackButton"].firstMatch
        if back.exists { back.tap() } else { app.navigationBars.buttons.element(boundBy: 0).tap() }
        app.segmentedControls.buttons["Stats"].tap()
        XCTAssertTrue(app.buttons["exportButton"].waitForExistence(timeout: 5))
        shot("Stats week")
        // By position, so the test runs in any language.
        app.segmentedControls.buttons.element(boundBy: 1).tap(); sleep(1); shot("Stats month")
        app.segmentedControls.buttons.element(boundBy: 2).tap(); sleep(1); shot("Stats all")
        #endif
    }

    @MainActor
    func testWhatsNewTourPagesThroughToStart() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-ShowWhatsNew"]
        app.launch()
        let titles = ["Type it, start it", "Everything ready at once"]
        for (index, title) in titles.enumerated() {
            XCTAssertTrue(app.staticTexts[title].waitForExistence(timeout: index == 0 ? 10 : 5), title)
            // The label is drawn in capitals; match it case-insensitively.
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label ==[c] %@",
                "New in \(WhatsNewVersion.current) · \(index + 1) of \(titles.count)")).firstMatch.exists, title)
            // The room pages come in within 4 s.
            sleep(4)
            let page = XCTAttachment(screenshot: app.screenshot())
            page.name = "What's New page \(index + 1)"
            page.lifetime = .keepAlways
            add(page)
            if index < titles.count - 1 {
                app.buttons["Continue"].tap()
            } else {
                XCTAssertFalse(app.buttons["Continue"].exists)
            }
        }
        app.buttons["Start"].tap()
        XCTAssertTrue(app.buttons["New"].waitForExistence(timeout: 5) || app.navigationBars["Mine"].waitForExistence(timeout: 5))
        for title in titles { XCTAssertFalse(app.staticTexts[title].exists, title) }
        // The same pages at the largest text size and in Arabic (screenshots only).
        var looks = [("largest text", ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"], titles.count)]
        if UIDevice.current.userInterfaceIdiom == .phone { looks.append(("Arabic", ["-AppleLanguages", "(ar)", "-AppleLocale", "ar_SA"], titles.count)) }
        for (name, args, count) in looks {
            app.terminate()
            app.launchArguments = ["-ShowWhatsNew"] + args
            app.launch()
            for index in 0..<count {
                XCTAssertTrue(app.buttons["whatsNewNext"].waitForExistence(timeout: 10), name)
                sleep(4)
                let page = XCTAttachment(screenshot: app.screenshot())
                page.name = "What's New page \(index + 1), \(name)"
                page.lifetime = .keepAlways
                add(page)
                app.buttons["whatsNewNext"].tap()
            }
            XCTAssertFalse(app.buttons["whatsNewNext"].waitForExistence(timeout: 2), name)
        }
    }

    @MainActor
    func testEditRenamesCountdownInPlace() throws {
        let app = XCUIApplication()
        let id = UUID().uuidString
        var share = URLComponents(string: "https://lokii49.github.io/sharedTimer/t.html")!
        share.queryItems = [
            URLQueryItem(name: "id", value: id),
            URLQueryItem(name: "label", value: "Edit Me UI"),
            URLQueryItem(name: "end", value: String(Date().addingTimeInterval(86_400).timeIntervalSince1970)),
            URLQueryItem(name: "dur", value: "86400"),
            URLQueryItem(name: "kind", value: "countdown"),
            URLQueryItem(name: "alarm", value: "0"),
            URLQueryItem(name: "vib", value: "0")
        ]
        let detail = try XCTUnwrap(URL(string: "sharedtimer://timer/" + id))
        widgetTestURL = detail
        app.open(try XCTUnwrap(share.url))
        let addButton = app.buttons["Add to My Timers"]
        XCTAssertTrue(addButton.waitForExistence(timeout: 10))
        addButton.tap()
        if app.alerts.buttons["Not Now"].exists { app.alerts.buttons["Not Now"].tap() }
        app.open(detail)

        let edit = app.buttons["Edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 10))
        edit.tap()
        let save = app.buttons["Save"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        XCTAssertFalse(save.isEnabled)
        let field = app.textFields["Label"]
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        // Typing before the keyboard is up was sometimes lost (Save stayed disabled).
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 20) + "Edited UI")
        // Save enables a moment after the last keystroke lands (seen in a recording:
        // read at once, it was still disabled under a full suite's load).
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: save)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 5), .completed)
        // On iPad the keyboard lifts the form sheet: a tap aimed while it moved landed
        // where Save had been. Wait until Save stays put.
        var frame = save.frame
        for _ in 0..<10 {
            Thread.sleep(forTimeInterval: 0.3)
            if save.frame == frame { break }
            frame = save.frame
        }
        save.tap()
        // The sheet's own preview card says "Edited UI" too: wait for it to close first.
        XCTAssertTrue(save.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Edited UI"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Edit Me UI"].exists)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Countdown after Edit"
        attachment.lifetime = .keepAlways
        add(attachment)
        app.buttons["Delete"].tap()
        widgetTestURL = nil
    }

    /// A shared yearly countdown (the tallest detail screen: Next Year row, Repeats
    /// yearly line) at the largest text size must still offer a reachable Delete.
    @MainActor
    func testDetailDeleteStaysReachableAtLargestTextSize() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        let id = UUID().uuidString
        let target = Date().addingTimeInterval(3600)
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = .gmt
        let parts = calendar.dateComponents([.month, .day, .hour, .minute, .second], from: target)
        let envelope: [String: Any] = ["version": 1, "recurrence": ["month": parts.month!, "day": parts.day!,
            "hour": parts.hour!, "minute": parts.minute!, "second": parts.second!, "timeZoneID": "GMT"]]
        let json = try JSONSerialization.data(withJSONObject: envelope)
        var share = URLComponents(string: "https://mirrornotes.org/timer")!
        share.queryItems = [URLQueryItem(name: "id", value: id), URLQueryItem(name: "label", value: "Large Text Delete"),
            URLQueryItem(name: "end", value: String(target.timeIntervalSince1970)), URLQueryItem(name: "dur", value: "3600"),
            URLQueryItem(name: "kind", value: "countdown"), URLQueryItem(name: "alarm", value: "0"), URLQueryItem(name: "vib", value: "0"),
            URLQueryItem(name: "annual", value: String(data: json, encoding: .utf8))]
        let detail = try XCTUnwrap(URL(string: "sharedtimer://timer/" + id))
        widgetTestURL = detail
        app.open(try XCTUnwrap(share.url))
        let addButton = app.buttons["Add to My Timers"]
        XCTAssertTrue(addButton.waitForExistence(timeout: 10))
        addButton.tap()
        if app.alerts.buttons["Not Now"].exists { app.alerts.buttons["Not Now"].tap() }
        app.open(detail)
        let delete = app.buttons["Delete"]
        XCTAssertTrue(delete.waitForExistence(timeout: 10))
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Detail at largest text size"
        attachment.lifetime = .keepAlways
        add(attachment)
        if !delete.isHittable { app.swipeUp() }
        XCTAssertTrue(delete.isHittable, "Delete is off-screen at the largest text size")
        delete.tap()
        widgetTestURL = nil
    }

    @MainActor
    func testYearlyCountdownImportCanSkipPauseResumeAndDelete() throws {
        let app = XCUIApplication()
        let id = UUID().uuidString
        let target = Date().addingTimeInterval(3600)
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = .gmt
        let parts = calendar.dateComponents([.month, .day, .hour, .minute, .second], from: target)
        let envelope: [String: Any] = ["version": 1, "recurrence": ["month": parts.month!, "day": parts.day!,
            "hour": parts.hour!, "minute": parts.minute!, "second": parts.second!, "timeZoneID": "GMT"]]
        let json = try JSONSerialization.data(withJSONObject: envelope)
        var share = URLComponents(string: "https://lokii49.github.io/sharedTimer/t.html")!
        share.queryItems = [URLQueryItem(name: "id", value: id), URLQueryItem(name: "label", value: "Yearly Countdown UI"),
            URLQueryItem(name: "end", value: String(target.timeIntervalSince1970)), URLQueryItem(name: "dur", value: "3600"),
            URLQueryItem(name: "kind", value: "countdown"), URLQueryItem(name: "alarm", value: "0"), URLQueryItem(name: "vib", value: "0"),
            URLQueryItem(name: "annual", value: String(data: json, encoding: .utf8))]
        let detail = try XCTUnwrap(URL(string: "sharedtimer://timer/" + id))
        widgetTestURL = detail
        app.open(try XCTUnwrap(share.url))
        XCTAssertTrue(app.staticTexts["Shared yearly countdown from a link"].waitForExistence(timeout: 10))
        app.buttons["Add to My Timers"].tap()
        if app.alerts.buttons["Not Now"].exists { app.alerts.buttons["Not Now"].tap() }
        app.open(detail)
        // The zone in words, as the app shows it (UI audit B21), not its id.
        let zoneName = TimeZone(identifier: "GMT")!.localizedName(for: .generic, locale: .current) ?? "GMT"
        XCTAssertTrue(app.staticTexts["Repeats yearly · \(zoneName)"].waitForExistence(timeout: 10))
        app.buttons["Next Year"].tap()
        let next = try XCTUnwrap(calendar.date(byAdding: .year, value: 1, to: target))
        // The readable date the countdown shows (TimeFormat.dateDisplay, since 90ffff5).
        XCTAssertTrue(app.staticTexts[next.formatted(.dateTime.day().month(.abbreviated).year())].waitForExistence(timeout: 10))
        app.buttons["Pause"].tap()
        XCTAssertTrue(app.buttons["Resume"].waitForExistence(timeout: 5))
        app.buttons["+1:00"].tap()
        app.buttons["Resume"].tap()
        XCTAssertTrue(app.buttons["Pause"].waitForExistence(timeout: 5))
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Yearly countdown after Next Year"
        attachment.lifetime = .keepAlways
        add(attachment)
        app.buttons["Delete"].tap()
        widgetTestURL = nil
    }

    @MainActor
    func testNewCountdownOffersCalendarImportAndYearlyRepeat() throws {
        let app = XCUIApplication()
        app.launch()
        // The menu sometimes misses the first tap right after launch.
        app.buttons["New"].tap()
        if !app.buttons["New Countdown"].waitForExistence(timeout: 3) { app.buttons["New"].tap() }
        app.buttons["New Countdown"].tap()
        // D8 · A: a Repeat menu (Never / Daily / Weekly / Monthly / Yearly).
        let repeatMenu = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Repeat")).firstMatch
        XCTAssertTrue(repeatMenu.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Import from Calendar"].exists)
        repeatMenu.tap()
        let weekly = app.buttons["Weekly"]
        XCTAssertTrue(weekly.waitForExistence(timeout: 5))
        weekly.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Every ")).firstMatch.waitForExistence(timeout: 5))
        repeatMenu.tap()
        let yearly = app.buttons["Yearly"]
        XCTAssertTrue(yearly.waitForExistence(timeout: 5))
        yearly.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "February 29 uses February 28")).firstMatch.exists)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "New countdown yearly and Calendar options"
        attachment.lifetime = .keepAlways
        add(attachment)
        app.buttons["Cancel"].tap()
    }

    @MainActor
    func testCalendarImportLoadsEventsWithFullAccess() throws {
        let monitor = addUIInterruptionMonitor(withDescription: "Calendar full access") { alert in
            guard alert.label.localizedCaseInsensitiveContains("calendar") else { return false }
            let allow = alert.buttons.allElementsBoundByIndex.first {
                $0.label.localizedCaseInsensitiveContains("allow") && !$0.label.localizedCaseInsensitiveContains("don't")
            }
            guard let allow else { return false }
            allow.tap()
            return true
        }
        defer { removeUIInterruptionMonitor(monitor) }
        let app = XCUIApplication()
        // Start from "not asked" so every run answers the real prompt. A denial
        // left by an earlier run used to send the test into Settings, looking for
        // the "Calendars" row: on the iOS 27.2 simulator "Open Settings" lands on
        // Settings' root page, not Timer's, so the row (Apps › Timer › Calendars,
        // still there) wasn't on screen (1.0.14 C1, probed 2026-12-15).
        app.resetAuthorizationStatus(for: .calendar)
        app.launch()
        app.buttons["New"].tap()
        app.buttons["New Countdown"].tap()
        let importButton = app.buttons["Import from Calendar"]
        XCTAssertTrue(importButton.waitForExistence(timeout: 10))
        importButton.tap()
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        // firstMatch: the permission alert sometimes exposes the button twice
        // ("Multiple matching elements"), which failed this test intermittently.
        let allow = system.buttons["Allow Full Access"].firstMatch
        XCTAssertTrue(allow.waitForExistence(timeout: 10), "the reset permission should prompt")
        allow.tap()
        // On the iPad simulator the alert sometimes ignores the first tap (seen
        // 2026-12-18: the alert stayed up over the import sheet): tap its centre again.
        if !allow.waitForNonExistence(timeout: 3) {
            allow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        XCTAssertTrue(app.navigationBars["Import from Calendar"].waitForExistence(timeout: 10))
        let loading = app.staticTexts["Loading events…"]
        let loaded = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: loading)
        XCTAssertEqual(XCTWaiter.wait(for: [loaded], timeout: 15), .completed)
        XCTAssertFalse(app.staticTexts["Allow Calendar access in Settings to choose an event. You can also enter a date yourself."].exists)
        XCTAssertFalse(app.staticTexts["Calendar events couldn’t be loaded. Try again or enter a date yourself."].exists)
        XCTAssertTrue(app.staticTexts["Choose an event in the next year. Its title and start time become your countdown; Calendar stays unchanged."].exists)
        app.navigationBars["Import from Calendar"].buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Repeat")).firstMatch.waitForExistence(timeout: 5))
        app.buttons["Cancel"].tap()
    }

    @MainActor
    func testLaunchPerformance() throws {
        // This measures how long it takes to launch your application.
        measure(metrics: [XCTApplicationLaunchMetric()]) {
            XCUIApplication().launch()
        }
    }
}

private extension XCUIElement {
    @discardableResult
    func waitForHittable(timeout: TimeInterval) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end { if exists && isHittable { return true }; usleep(100_000) }
        return exists && isHittable
    }
}

/// The tour's version, kept beside the UI test so a new tour updates both.
enum WhatsNewVersion {
    static let current = "1.0.18"
}

extension XCUIElement {
    /// Waits for the selected trait (a tab bar button after a tap or a slide).
    func waitForSelected(timeout: TimeInterval) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isSelected == true"), object: self)
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }
}
