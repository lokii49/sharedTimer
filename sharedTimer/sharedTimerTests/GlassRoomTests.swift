import Testing
import Foundation
import SwiftUI
@testable import sharedTimer

/// Glass Room cards (G1): what a timer's card says, and its ring.
struct GlassRoomTests {
    @Test func aRunningTimerSaysWhenItEndsInSentenceCase() {
        let now = Date()
        let payload = TimerPayload(id: "t", label: "Pasta", endDate: now.addingTimeInterval(402), duration: 1080)
        let text = GlassRoom.cardText(for: payload, at: now, acknowledged: false)
        let ends = String(localized: "ends \(payload.endDate.formatted(date: .omitted, time: .shortened))")
        #expect(text.time == TimeFormat.display(payload.remaining))
        #expect(text.timeIsDigits && !text.overtime)
        #expect(text.subtitle == GlassRoom.sentence(ends))
        #expect(text.subtitle?.first?.isUppercase == true)
        // Someone else's change joins the line (G1: "Ends 7:42 PM · Maya paused 2 min ago").
        #expect(GlassRoom.cardText(for: payload, at: now, acknowledged: false, change: "Maya paused 2 min ago").subtitle
                == GlassRoom.sentence(ends) + " · Maya paused 2 min ago")
    }

    /// The caption and the digits round the same way: "00:27" beside "28 secs left"
    /// read as two different timers (seen on the simulator, 2026-12-18).
    @Test func aPausedCardsCaptionMatchesItsDigits() {
        let now = Date()
        let paused = TimerPayload(id: "q", label: "Tea", endDate: now.addingTimeInterval(27.6), duration: 30).paused(at: now)
        let text = GlassRoom.cardText(for: paused, at: now, acknowledged: false)
        #expect(text.time == TimeFormat.display(27.6))
        let left = Duration.seconds(27).formatted(.units(allowed: [.days, .hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 1))
        #expect(text.subtitle == String(localized: "Paused") + " · " + String(localized: "\(left) left"))
    }

    @Test func pausedAndFinishedTimersSayWhatTheyAre() {
        let now = Date()
        var paused = TimerPayload(id: "p", label: "Laundry", endDate: now.addingTimeInterval(1080), duration: 2700)
        paused = paused.paused(at: now)
        // G1: "Paused · 18 min left".
        let left = Duration.seconds(1080).formatted(.units(allowed: [.days, .hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 1))
        #expect(GlassRoom.cardText(for: paused, at: now, acknowledged: false).subtitle
                == String(localized: "Paused") + " · " + String(localized: "\(left) left"))
        #expect(GlassRoom.symbol(for: paused) == "pause.fill")
        #expect(GlassRoom.ringColor(for: paused, at: now) == GlassRoom.mist)

        let done = TimerPayload(id: "d", label: "Tea", endDate: now.addingTimeInterval(-12), duration: 240)
        let text = GlassRoom.cardText(for: done, at: now, acknowledged: false)
        #expect(text.overtime && text.time == "+0:12")
        #expect(GlassRoom.cardText(for: done, at: now, acknowledged: true).overtime == false)
        #expect(GlassRoom.ringColor(for: done, at: now) == GlassRoom.done)
    }

    /// G11: "Ended 7:42 PM", with the day once it wasn't today.
    @Test func aFinishedTimerSaysWhenItEnded() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Kolkata"))
        let end = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 19, minute: 42)))
        let done = TimerPayload(id: "d", label: "Pasta", endDate: end, duration: 600)
        #expect(TimerSubtitle.endedText(for: done, now: end.addingTimeInterval(12), calendar: calendar)
                == String(localized: "Ended \(end.formatted(date: .omitted, time: .shortened))"))
        #expect(TimerSubtitle.endedText(for: done, now: end.addingTimeInterval(86_400 * 2), calendar: calendar)
                == String(localized: "Ended \(end.formatted(date: .abbreviated, time: .shortened))"))
    }

    @Test func theRingTakesTheTimersSkyFamily() {
        let now = Date()
        func ring(_ duration: TimeInterval) -> Color {
            GlassRoom.ringColor(for: TimerPayload(id: "r", label: "r", endDate: now.addingTimeInterval(duration / 2), duration: duration), at: now)
        }
        #expect(ring(600) == GlassRoom.ember)
        #expect(ring(7200) == GlassRoom.dusk)
        #expect(ring(200_000) == GlassRoom.night)
    }

    @Test func sentenceCaseOnlyTouchesTheFirstLetter() {
        #expect(GlassRoom.sentence("ends 3:05 PM") == "Ends 3:05 PM")
        #expect(GlassRoom.sentence("") == "")
        #expect(GlassRoom.sentence("é là") == "É là")
    }
}
