//
//  WhatsNewTests.swift
//  sharedTimerTests
//

import Foundation
import Testing
@testable import sharedTimer

struct WhatsNewTests {
    @Test func versionsCompareNumerically() {
        #expect(WhatsNew.compare("1.0.10", "1.0.9") == .orderedDescending)
        #expect(WhatsNew.compare("1.0", "1.0.0") == .orderedSame)
        #expect(WhatsNew.compare("1.0.3", "1.0.4") == .orderedAscending)
        #expect(WhatsNew.compare("2", "1.9.9") == .orderedDescending)
    }

    @Test func updatingIntoTheTourShowsItOnce() {
        #expect(WhatsNew.contentVersion == "1.0.17")
        // A pre-1.0.4 install never stored a seen version; existing timer data marks it an update.
        #expect(WhatsNew.shouldShow(seenVersion: nil, currentVersion: "1.0.17", isExistingInstall: true))
        #expect(!WhatsNew.shouldShow(seenVersion: "1.0.17", currentVersion: "1.0.17", isExistingInstall: true))
        // Saw the 1.0.16 tour: the 1.0.17 one is new.
        #expect(WhatsNew.shouldShow(seenVersion: "1.0.16", currentVersion: "1.0.17", isExistingInstall: true))
        // Numeric compare, not "1.0.17" < "1.0.9".
        #expect(WhatsNew.shouldShow(seenVersion: "1.0.9", currentVersion: "1.0.17", isExistingInstall: true))
    }

    @Test func freshInstallNeverShows() {
        #expect(!WhatsNew.shouldShow(seenVersion: nil, currentVersion: "1.0.17", isExistingInstall: false))
    }

    @Test func laterVersionWithoutItsOwnTourStaysQuiet() {
        #expect(!WhatsNew.shouldShow(seenVersion: "1.0.17", currentVersion: "1.0.18", isExistingInstall: true))
        // Skipped 1.0.17 entirely (updated 1.0.16 → 1.0.18): still sees the 1.0.17 tour.
        #expect(WhatsNew.shouldShow(seenVersion: "1.0.16", currentVersion: "1.0.18", isExistingInstall: true))
        // An older build than the tour's version never shows it (1.0.16 with this tour's code).
        #expect(!WhatsNew.shouldShow(seenVersion: nil, currentVersion: "1.0.16", isExistingInstall: true))
    }

    @Test func consumingMarksTheVersionSeen() throws {
        let suite = "WhatsNewTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(WhatsNew.contentVersion, forKey: WhatsNew.seenVersionKey)
        #expect(!WhatsNew.consumeLaunchPresentation(defaults: defaults))
        #expect(defaults.string(forKey: WhatsNew.seenVersionKey) == Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
    }

    @Test func everyPageHasCopy() {
        // Owner's pick B, and C on an iPhone Duo (2026-12-25): Picture in Picture, Mine's
        // status line, then opening the Duo; all on the room.
        for (onDuo, arts) in [(false, [WhatsNew.Art.floatOver, .statusLine]), (true, [.floatOver, .statusLine, .duo])] {
            let pages = WhatsNew.features(onDuo: onDuo)
            #expect(pages.map(\.art) == arts)
            #expect(pages.map(\.id) == Array(0..<arts.count))
            #expect(pages.allSatisfy { !$0.title.isEmpty && !$0.body.isEmpty })
            #expect(pages.allSatisfy { !$0.art.isCelebration })
        }
        #expect(WhatsNew.features(onDuo: false)[0].path.count == 3)
    }
}
