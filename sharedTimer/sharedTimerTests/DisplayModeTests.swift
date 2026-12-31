//
//  DisplayModeTests.swift
//  sharedTimerTests
//
//  Show on Screen (DisplayMode.swift): what each state says, and that the QR is only
//  ever the snapshot link.
//

import Foundation
import Testing
@testable import sharedTimer

struct DisplayModeTests {
    private let now = ISO8601DateFormatter().date(from: "2026-12-11T12:00:00Z")!

    @Test func multiDayCountdownSplitsDaysFromTheClock() {
        let countdown = TimerPayload(id: "display-c", label: "Night Market", endDate: now.addingTimeInterval(99 * 86400 + 7 * 3600 + 38 * 60 + 12),
                                     duration: 100 * 86400, kind: .countdown)
        let content = DisplayContent.make(countdown, at: now)
        #expect(content.status == .running)
        #expect(content.digits == TimeFormat.remaining(99 * 86400 + 7 * 3600 + 38 * 60 + 12))
        #expect(content.days == String(localized: "\(99)d", comment: "Compact days"))
        #expect(content.clock == "07:38:12")
        #expect(content.title == "Night Market")
        #expect(content.detail != nil)
        #expect(content.isOvertime == false)
        let elapsed = try! #require(content.elapsed)
        #expect(abs(elapsed - 0.0074) < 0.001)
    }

    @Test func underADayTheClockTakesTheBigLine() {
        let timer = TimerPayload(id: "display-t", label: "Bake sale", endDate: now.addingTimeInterval(3 * 3600 + 125), duration: 14_400)
        let content = DisplayContent.make(timer, at: now)
        #expect(content.days == nil)
        #expect(content.clock == "3:02:05")
        #expect(content.digits == "3:02:05")
    }

    @Test func pausedFreezesItsTime() {
        let paused = TimerPayload(id: "display-p", label: "Halftime", endDate: now.addingTimeInterval(600), duration: 900, pausedRemaining: 421)
        let content = DisplayContent.make(paused, at: now.addingTimeInterval(500))
        #expect(content.status == .paused)
        #expect(content.clock == "07:01")
        #expect(content.caption == String(localized: "Paused"))
    }

    @Test func finishedCountsOvertimeUntilAcknowledged() {
        let done = TimerPayload(id: "display-f-\(UUID().uuidString)", label: "Doors open", endDate: now.addingTimeInterval(-95), duration: 600)
        let content = DisplayContent.make(done, at: now)
        #expect(content.status == .finished)
        #expect(content.isOvertime)
        #expect(content.digits == "+01:35")
        #expect(content.elapsed == nil)

        let stopped = DisplayContent.make(done, at: now, acknowledgedEnd: done.endDate)
        #expect(stopped.isOvertime == false)
        #expect(stopped.digits == "00:00")

        let longAgo = DisplayContent.make(done, at: now.addingTimeInterval(TimerPayload.overtimeLimit))
        #expect(longAgo.isOvertime == false)
    }

    @Test func pendingSequenceShowsWhenItStarts() {
        let phases = [SequencePhase(label: "Work", duration: 1500), SequencePhase(label: "Rest", duration: 300)]
        let start = now.addingTimeInterval(7200)
        let pending = TimerPayload(id: "display-s", label: "Work", endDate: start.addingTimeInterval(1500), duration: 1500,
                                   sequence: SequenceInfo(phases: phases, loopCount: 2, phaseIndex: 0, loopIndex: 0),
                                   scheduledStartDate: start)
        let content = DisplayContent.make(pending, at: now)
        #expect(content.status == .pending)
        #expect(content.digits == Sky.pendingStartText(for: start, at: now))
        #expect(content.detail == Sky.pendingSequenceCaption(pending.sequence!))
    }

    @Test func runningSequenceShowsItsCurrentPhase() {
        let phases = [SequencePhase(label: "Work", duration: 60), SequencePhase(label: "Rest", duration: 30)]
        let sequence = TimerPayload(id: "display-r", label: "Work", endDate: now.addingTimeInterval(60), duration: 60,
                                    sequence: SequenceInfo(phases: phases, loopCount: 2, phaseIndex: 0, loopIndex: 0))
        let content = DisplayContent.make(sequence, at: now.addingTimeInterval(70))
        #expect(content.title == "Rest")
        #expect(content.clock == "00:20")
        #expect(content.detail == sequence.advancedSequence(at: now.addingTimeInterval(70)).sequenceCaption)
    }

    /// Warn the room (1.0.18 A3): amber at or under its threshold, red at or under its
    /// own, only while running, with the threshold in words under the time.
    @Test func roomWarningTurnsAmberThenRedWhileRunning() {
        let warning = RoomWarning(amberAt: 300, redAt: 60)
        let timer = TimerPayload(id: "display-warn", label: "Pasta", endDate: now.addingTimeInterval(600), duration: 600)
        let table: [(TimeInterval, RoomWarning.Stage, String?)] = [
            (0, .none, nil), (299, .none, nil), (300, .amber, "5 min left"), (302, .amber, "5 min left"),
            (539, .amber, "5 min left"), (540, .red, "1 min left"), (599, .red, "1 min left")
        ]
        for (elapsed, stage, words) in table {
            let content = DisplayContent.make(timer, at: now.addingTimeInterval(elapsed), warning: warning)
            #expect(content.warning == stage, "at +\(elapsed)")
            if let words { #expect(content.detail == words, "at +\(elapsed)") }
        }
        // Off: never a stage, the detail as before.
        let off = DisplayContent.make(timer, at: now.addingTimeInterval(580))
        #expect(off.warning == .none)
        #expect(off == DisplayContent.make(timer, at: now.addingTimeInterval(580), warning: nil))
        // Paused, finished and scheduled keep their own screens.
        #expect(DisplayContent.make(timer.paused(at: now.addingTimeInterval(580)), at: now.addingTimeInterval(590), warning: warning).warning == .none)
        #expect(DisplayContent.make(timer, at: now.addingTimeInterval(700), warning: warning).warning == .none)
        // A run shorter than the thresholds is red from its start.
        let short = TimerPayload(id: "display-warn-short", label: "Plank", endDate: now.addingTimeInterval(45), duration: 45)
        #expect(DisplayContent.make(short, at: now, warning: warning).warning == .red)
        // A sequence keeps its phase beside the words.
        let phases = [SequencePhase(label: "Work", duration: 240), SequencePhase(label: "Rest", duration: 30)]
        let sequence = TimerPayload(id: "display-warn-seq", label: "Work", endDate: now.addingTimeInterval(240), duration: 240,
                                    sequence: SequenceInfo(phases: phases, loopCount: 2, phaseIndex: 0, loopIndex: 0))
        let phase = DisplayContent.make(sequence, at: now, warning: warning)
        #expect(phase.warning == .amber)
        #expect(phase.detail == "5 min left · " + sequence.sequenceCaption!)
        #expect(RoomWarning.words(30) == "30 sec left")
    }

    @Test func roomWarningSettingAndLink() throws {
        let defaults = try #require(UserDefaults(suiteName: "room-warning-\(UUID().uuidString)"))
        #expect(RoomWarning.stored(defaults) == nil, "off until switched on")
        defaults.set(true, forKey: RoomWarning.enabledKey)
        #expect(RoomWarning.stored(defaults) == .standard)
        defaults.set(600.0, forKey: RoomWarning.amberKey)
        defaults.set(120.0, forKey: RoomWarning.redKey)
        #expect(RoomWarning.stored(defaults) == RoomWarning(amberAt: 600, redAt: 120))
        defaults.set(900.0, forKey: RoomWarning.redKey)
        #expect(RoomWarning.stored(defaults) == .standard, "red not under amber falls back")
        #expect(RoomWarning.valid(amberAt: 60, redAt: 60) == nil)
        #expect(RoomWarning.valid(amberAt: .infinity, redAt: 60) == nil)
        #expect(RoomWarning.redChoices(below: 120) == [30, 60])
        for amber in RoomWarning.amberChoices { #expect(!RoomWarning.redChoices(below: amber).isEmpty) }

        let timer = TimerPayload(id: "display-warn-tv-\(UUID().uuidString)", label: "Pasta", endDate: now.addingTimeInterval(600), duration: 600)
        let tv = try #require(DisplayQR.tvURL(for: timer, showsQR: true, warning: RoomWarning(amberAt: 300, redAt: 60)))
        #expect(tv.absoluteString == timer.url().absoluteString + "&display=1&warn=300,60")
        #expect(DisplayQR.tvURL(for: timer, showsQR: true)!.absoluteString == timer.url().absoluteString + "&display=1")
    }

    @Test func qrIsTheSnapshotLinkAndNeverForAViewOnlyShare() {
        let timer = TimerPayload(id: "display-qr-\(UUID().uuidString)", label: "Market", endDate: now.addingTimeInterval(600), duration: 600)
        let url = try! #require(DisplayQR.url(for: timer))
        #expect(url == timer.url())
        #expect(!url.absoluteString.contains("ckshare"))

        TimerStore.setReadOnly(id: timer.id, true)
        defer { TimerStore.setReadOnly(id: timer.id, false) }
        #expect(DisplayQR.url(for: timer) == nil)
    }

    /// The web display link (`display=1`, the TV link) and a live share (`ckshare`) are extra
    /// query items: the app must decode exactly the payload the plain link carries.
    @Test func linkDecodeIgnoresDisplayAndCkshareItems() throws {
        let end = Date().addingTimeInterval(3600)
        let plain = TimerPayload(id: "display-link-plain", label: "C++ & co = 100%", endDate: end, duration: 900,
                                 pausedRemaining: 754, alarmEnabled: false, vibrationEnabled: true, updatedAt: now)
            .extended(by: 120)
        let phases = [SequencePhase(label: "Work", duration: 1500), SequencePhase(label: "Rest", duration: 300)]
        let sequence = TimerPayload(id: "display-link-seq", label: "Work", endDate: end, duration: 1500,
                                    sequence: SequenceInfo(phases: phases, loopCount: 3, phaseIndex: 0, loopIndex: 1), updatedAt: now)
        let annual = TimerPayload(label: "Birthday", duration: 86400 * 30, kind: .countdown,
                                  recurrence: AnnualRecurrence(date: Date().addingTimeInterval(86400 * 30), timeZone: TimeZone(identifier: "Asia/Kolkata")!))
        let share = try #require(URL(string: "https://www.icloud.com/share/0abcDEF_ghi#Timer"))
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys

        for payload in [plain, sequence, annual] {
            let base = payload.url()
            let expected = try encoder.encode(try #require(TimerPayload.from(url: base)))
            let query = try #require(base.query(percentEncoded: true))
            let live = payload.url(liveShare: share)
            let variants = [
                URL(string: base.absoluteString + "&display=1"),
                URL(string: base.absoluteString + "&display=1&qr=0&warn=300,60"),
                URL(string: base.absoluteString.replacingOccurrences(of: "?" + query, with: "?display=1&" + query)),
                URL(string: live.absoluteString + "&display=1"),
                live
            ]
            for variant in variants {
                let url = try #require(variant)
                let decoded = try #require(TimerPayload.from(url: url), "\(url)")
                #expect(try encoder.encode(decoded) == expected, "\(url)")
            }
        }
        #expect(plain.url(liveShare: share).absoluteString.contains("ckshare="))
    }

    @Test func tvLinkIsTheSnapshotInDisplayModeAndNeverForAViewOnlyShare() throws {
        // A label with a plus and a space: appending must not re-encode them.
        let timer = TimerPayload(id: "display-tv-\(UUID().uuidString)", label: "Bake sale + raffle", endDate: now.addingTimeInterval(600), duration: 600)
        let tv = try #require(DisplayQR.tvURL(for: timer, showsQR: true))
        #expect(tv.absoluteString == timer.url().absoluteString + "&display=1")
        #expect(!tv.absoluteString.contains("ckshare"))
        // The app still reads it as the same timer.
        let decoded = try #require(TimerPayload.from(url: tv))
        #expect(decoded.id == timer.id && decoded.label == timer.label)
        #expect(abs(decoded.endDate.timeIntervalSince(timer.endDate)) < 1)

        #expect(DisplayQR.tvURL(for: timer, showsQR: false)!.absoluteString.hasSuffix("&display=1&qr=0"))
        TimerStore.setReadOnly(id: timer.id, true)
        defer { TimerStore.setReadOnly(id: timer.id, false) }
        // View-only: no TV link at all, like the QR code.
        #expect(DisplayQR.tvURL(for: timer, showsQR: true) == nil)
    }

    @Test func theScreensShapePicksTheLayout() {
        // A phone held upright, held sideways, a TV, an iPad either way.
        #expect(DisplayLayout.fitting(CGSize(width: 402, height: 874)) == .portrait)
        #expect(DisplayLayout.fitting(CGSize(width: 874, height: 402)) == .corner)
        #expect(DisplayLayout.fitting(CGSize(width: 1920, height: 1080)) == .corner)
        #expect(DisplayLayout.fitting(CGSize(width: 1024, height: 1366)) == .portrait)
        #expect(DisplayLayout.fitting(CGSize(width: 500, height: 500)) == .portrait)
        // The long side follows a long screen, so a sideways phone fills edge to edge…
        #expect(DisplayLayout.corner.canvas(for: CGSize(width: 874, height: 402)).width > 1500)
        #expect(DisplayLayout.portrait.canvas(for: CGSize(width: 402, height: 874)).height > 1500)
        // …and never drops below the 16:9 / 9:16 layout on a squarer one.
        #expect(DisplayLayout.corner.canvas(for: CGSize(width: 1366, height: 1024)) == CGSize(width: 1280, height: 720))
        #expect(DisplayLayout.portrait.canvas(for: CGSize(width: 1024, height: 1366)) == CGSize(width: 720, height: 1280))
    }
}
