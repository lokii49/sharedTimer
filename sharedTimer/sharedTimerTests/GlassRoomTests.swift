import Testing
import Foundation
import SwiftUI
@testable import sharedTimer

/// Glass Room cards (G1): what a timer's card says, and its ring.
struct GlassRoomTests {
    /// The ring's symbol says the type: timer, countdown, sequence, and a celebration
    /// (a countdown underneath) its own sparkles; paused wins.
    @Test func aCelebrationsRingShowsSparkles() {
        let now = Date()
        let party = TimerPayload.composeCelebration(label: "New Year", target: now.addingTimeInterval(86_400 * 3),
                                                    message: "Happy New Year!", emoji: ["🎆"], effect: .fireworks,
                                                    floating: false, yearly: false, alarmEnabled: false, from: nil, at: now)
        #expect(GlassRoom.symbol(for: party) == "sparkles")
        #expect(GlassRoom.symbol(for: party.paused(at: now)) == "pause.fill")
        let countdown = TimerPayload(id: "c", label: "Trip", endDate: now.addingTimeInterval(86_400), duration: 86_400, kind: .countdown)
        #expect(GlassRoom.symbol(for: countdown) == "calendar")
        #expect(GlassRoom.symbol(for: TimerPayload(id: "t", label: "Tea", endDate: now.addingTimeInterval(60), duration: 60)) == "timer")
    }

    /// Both Lock Screen cards carry the celebration mark: sparkles on it, the kind's
    /// symbol without it (cards and alarms from older builds decode with none).
    @Test func lockScreenCardsShowSparklesForACelebration() throws {
        #expect(TimerKind.countdown.symbolName(celebration: true) == "sparkles")
        #expect(TimerKind.countdown.symbolName(celebration: nil) == "calendar")
        #expect(TimerKind.timer.symbolName(celebration: false) == "timer")

        let party = TimerAlarmMetadata(timerID: "p", label: "New Year", kind: .countdown, isCelebration: true)
        #expect(party.symbolName == "sparkles")
        let older = try JSONDecoder().decode(TimerAlarmMetadata.self,
                                             from: Data(#"{"timerID":"c","label":"Trip","kind":"countdown"}"#.utf8))
        #expect(older.isCelebration == nil && older.symbolName == "calendar")

        let state = try JSONDecoder().decode(TimerActivityAttributes.ContentState.self,
                                             from: JSONEncoder().encode(TimerActivityAttributes.ContentState(
                                                endDate: Date(), pausedRemaining: nil, kind: .countdown, celebration: true)))
        #expect(state.celebration == true)
    }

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

    /// A sequence's card breaks its line in two at the phase when the full one doesn't
    /// fit on one line, keeping the end time (owner's pick B, 2026-12-22).
    @Test func aSequenceCardBreaksItsLineAtThePhase() {
        let now = Date()
        let phases = [SequencePhase(label: "Focus", duration: 1500), SequencePhase(label: "Break", duration: 300)]
        let focus = TimerPayload(id: "s", label: "Focus", endDate: now.addingTimeInterval(1134), duration: 1500,
                                 sequence: SequenceInfo(phases: phases, loopCount: 4, phaseIndex: 0, loopIndex: 1))
        let text = GlassRoom.cardText(for: focus, at: now, acknowledged: false)
        let ends = GlassRoom.sentence(Sky.endText(for: focus, at: now))
        #expect(text.subtitle == ends + " · " + focus.sequenceCaption!)
        #expect(text.twoLineSubtitle == ends + "\n" + focus.sequenceCaption!)
        #expect(GlassRoom.cardText(for: focus, at: now, acknowledged: false, change: "Maya paused 2 min ago").twoLineSubtitle
                == ends + "\n" + focus.sequenceCaption! + " · Maya paused 2 min ago")
        #expect(GlassRoom.cardText(for: focus.paused(at: now), at: now, acknowledged: false).twoLineSubtitle?.hasPrefix(String(localized: "Paused")) == true)
        let plain = TimerPayload(id: "t", label: "Pasta", endDate: now.addingTimeInterval(402), duration: 1080)
        #expect(GlassRoom.cardText(for: plain, at: now, acknowledged: false).twoLineSubtitle == nil)
    }

    /// A countdown's row shows its date in the reader's language, never "2026-12-30"
    /// (that fixed form stays for text sent to other people).
    @Test func aCountdownRowShowsAReadableDate() {
        let now = Date()
        let end = now.addingTimeInterval(9 * 86_400)
        let countdown = TimerPayload(id: "c", label: "Mom's birthday", endDate: end, duration: 30 * 86_400, kind: .countdown)
        let line = GlassRoom.cardText(for: countdown, at: now, acknowledged: false).subtitle ?? ""
        #expect(line == GlassRoom.sentence(TimeFormat.dateDisplay(end)))
        #expect(!line.contains(TimeFormat.targetDate(end)))
    }

    /// In-app header D: "5 running · Pasta ends 3:44 PM", counting only running timers
    /// (not paused, scheduled or ended), naming the soonest; hidden when none runs.
    @Test func mineStatusLineCountsRunningTimersAndNamesTheSoonest() throws {
        let now = Date()
        let pasta = TimerPayload(id: "p", label: "Pasta", endDate: now.addingTimeInterval(600), duration: 900)
        let laundry = TimerPayload(id: "l", label: "Laundry", endDate: now.addingTimeInterval(1800), duration: 2700)
        let bread = TimerPayload(id: "b", label: "Bread proof", endDate: now.addingTimeInterval(300), duration: 1800).paused(at: now)
        var later = TimerPayload(id: "s", label: "Warm-up", endDate: now.addingTimeInterval(7200), duration: 600)
        later.scheduledStartDate = now.addingTimeInterval(6600)
        let done = TimerPayload(id: "d", label: "Tea", endDate: now.addingTimeInterval(-60), duration: 180)
        let trip = TimerPayload(id: "t", label: "Trip to Goa", endDate: now.addingTimeInterval(29 * 86_400), duration: 60 * 86_400, kind: .countdown)

        let all = try #require(GlassRoom.statusLine(for: [laundry, pasta, bread, later, done, trip], at: now))
        #expect(all.running == 3)
        #expect(all.next.id == "p")  // the paused one ends sooner on paper, but isn't running

        // A tag filter shows fewer: only those count (owner's "Go with 1").
        let filtered = try #require(GlassRoom.statusLine(for: [laundry], at: now))
        #expect(filtered.running == 1 && filtered.next.id == "l")

        // Nothing running: no line.
        #expect(GlassRoom.statusLine(for: [bread, later, done], at: now) == nil)
        #expect(GlassRoom.statusLine(for: [], at: now) == nil)

        // A timer gives its end time; a countdown its day, never a bare clock time.
        #expect(GlassRoom.statusNext(pasta).hasPrefix("Pasta"))
        #expect(GlassRoom.statusNext(pasta).contains(pasta.endDate.formatted(date: .omitted, time: .shortened)))
        let onlyTrip = try #require(GlassRoom.statusLine(for: [trip, bread], at: now))
        #expect(onlyTrip.running == 1)
        #expect(GlassRoom.statusNext(onlyTrip.next).contains(TimeFormat.dateDisplay(trip.endDate)))
    }
}
