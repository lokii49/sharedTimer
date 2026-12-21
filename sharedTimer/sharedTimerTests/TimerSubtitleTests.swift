//
//  TimerSubtitleTests.swift
//  sharedTimerTests
//

import Foundation
import Testing
@testable import sharedTimer

/// `TimerSubtitle.text` replaced three copies (detail screen, App Clip, Messages); these
/// pin what each branch says, and the one place the copies differed.
struct TimerSubtitleTests {
    let end = Date().addingTimeInterval(3600)

    private func clock(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }

    @Test func runningPausedFinishedAndCountdownLines() {
        let timer = TimerPayload(id: "sub-t", label: "Pasta", endDate: end, duration: 4000)
        #expect(TimerSubtitle.text(for: timer, done: false, pending: false) == String(localized: "ends at \(clock(end))"))
        #expect(TimerSubtitle.text(for: timer, done: true, pending: false) == String(localized: "Finished \(clock(end))"))

        let paused = TimerPayload(id: "sub-p", label: "Pasta", endDate: end, duration: 4000, pausedRemaining: 300)
        #expect(TimerSubtitle.text(for: paused, done: false, pending: false) == String(localized: "Paused"))
        // Done wins over paused, as in all three copies.
        #expect(TimerSubtitle.text(for: paused, done: true, pending: false) == String(localized: "Finished \(clock(end))"))

        let countdown = TimerPayload(id: "sub-c", label: "Trip", endDate: end, duration: 86400, kind: .countdown)
        #expect(TimerSubtitle.text(for: countdown, done: false, pending: false) == TimeFormat.dateDisplay(end))
    }

    @Test func pendingSequenceShowsItsFirstPhase() throws {
        let phases = [SequencePhase(label: "Work", duration: 1500), SequencePhase(label: "Rest", duration: 300)]
        let sequence = SequenceInfo(phases: phases, loopCount: 2, phaseIndex: 0, loopIndex: 0)
        let pending = TimerPayload(id: "sub-s", label: "Work", endDate: end, duration: 1500, sequence: sequence)
        let phaseText = try #require(Sky.pendingFirstPhaseText(sequence))
        #expect(TimerSubtitle.text(for: pending, done: false, pending: true) == phaseText)
        #expect(TimerSubtitle.text(for: pending, done: false, pending: true, scheduledIfNoPhase: true) == phaseText)
        // Not pending: the ordinary end line.
        #expect(TimerSubtitle.text(for: pending, done: false, pending: false) == String(localized: "ends at \(clock(end))"))
    }

    /// The copies differed only here: Clip and Messages said "Scheduled", the detail
    /// screen fell through to the end time.
    @Test func pendingWithNoPhaseFollowsEachCallersFallback() {
        let empty = SequenceInfo(phases: [], loopCount: 1, phaseIndex: 0, loopIndex: 0)
        let pending = TimerPayload(id: "sub-e", label: "Empty", endDate: end, duration: 60, sequence: empty)
        #expect(TimerSubtitle.text(for: pending, done: false, pending: true, scheduledIfNoPhase: true) == String(localized: "Scheduled"))
        #expect(TimerSubtitle.text(for: pending, done: false, pending: true) == String(localized: "ends at \(clock(end))"))
    }
}
