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
        #expect(WhatsNew.contentVersion == "1.0.18")
        // A pre-1.0.4 install never stored a seen version; existing timer data marks it an update.
        #expect(WhatsNew.shouldShow(seenVersion: nil, currentVersion: "1.0.18", isExistingInstall: true))
        #expect(!WhatsNew.shouldShow(seenVersion: "1.0.18", currentVersion: "1.0.18", isExistingInstall: true))
        // Saw the 1.0.17 tour: the 1.0.18 one is new.
        #expect(WhatsNew.shouldShow(seenVersion: "1.0.17", currentVersion: "1.0.18", isExistingInstall: true))
        // Numeric compare, not "1.0.18" < "1.0.9".
        #expect(WhatsNew.shouldShow(seenVersion: "1.0.9", currentVersion: "1.0.18", isExistingInstall: true))
    }

    @Test func freshInstallNeverShows() {
        #expect(!WhatsNew.shouldShow(seenVersion: nil, currentVersion: "1.0.18", isExistingInstall: false))
    }

    @Test func laterVersionWithoutItsOwnTourStaysQuiet() {
        #expect(!WhatsNew.shouldShow(seenVersion: "1.0.18", currentVersion: "1.0.19", isExistingInstall: true))
        // Skipped 1.0.18 entirely (updated 1.0.17 → 1.0.19): still sees the 1.0.18 tour.
        #expect(WhatsNew.shouldShow(seenVersion: "1.0.17", currentVersion: "1.0.19", isExistingInstall: true))
        // An older build than the tour's version never shows it (1.0.17 with this tour's code).
        #expect(!WhatsNew.shouldShow(seenVersion: nil, currentVersion: "1.0.17", isExistingInstall: true))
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
        // Owner's pick A (2026-12-26): the typing bar, then Ready at; both on the room.
        let pages = WhatsNew.features()
        #expect(pages.map(\.art) == [.typing, .readyAt])
        #expect(pages.map(\.id) == [0, 1])
        #expect(pages.allSatisfy { !$0.title.isEmpty && !$0.body.isEmpty })
        #expect(pages.allSatisfy { !$0.art.isCelebration })
    }

    /// The tour types its examples into the typing bar's picture: each language's
    /// translation must be something the bar reads as the picture says.
    @Test(arguments: ["en", "zh-Hans", "hi", "es", "ar", "fr", "bn", "pt-BR", "ru", "id"])
    func everyTypedExampleReads(_ language: String) throws {
        // The app's own strings (the test host), one language at a time.
        let bundle = try #require(Bundle.main.path(forResource: language, ofType: "lproj").flatMap(Bundle.init(path:))
                                  ?? (language == "en" ? Bundle.main : nil), "\(language).lproj")
        func text(_ key: String) -> String { bundle.localizedString(forKey: key, value: key, table: nil) }
        let now = Date(timeIntervalSince1970: 1_798_243_200) // 26 Dec 2026
        let gregorian = Calendar(identifier: .gregorian)
        let timers: [(String, TimeInterval)] = [("tea 4 min", 240), ("pasta 8 min", 480), ("run 30 min", 1800)]
        for (key, seconds) in timers {
            let typed = text(key)
            let entry = try #require(QuickEntry.parse(typed, now: now, calendar: gregorian, languages: [language]), "\(language): \(typed)")
            #expect(entry.kind == .timer(seconds), "\(language): \(typed)")
            #expect(!entry.label.isEmpty, "\(language): \(typed)")
        }
        let birthday = text("Mom’s birthday 3 May")
        let entry = try #require(QuickEntry.parse(birthday, now: now, calendar: gregorian, languages: [language]), "\(language): \(birthday)")
        guard case .countdown(let date, let yearly) = entry.kind else {
            Issue.record("\(language): \(birthday) read as \(entry.kind)"); return
        }
        let parts = gregorian.dateComponents([.month, .day], from: date)
        #expect(parts.month == 5 && parts.day == 3 && yearly, "\(language): \(birthday)")
        #expect(!entry.label.isEmpty, "\(language): \(birthday)")
    }
}

