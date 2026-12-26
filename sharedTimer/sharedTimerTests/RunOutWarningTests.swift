//
//  RunOutWarningTests.swift
//  sharedTimerTests
//
//  1.0.18 A6: a long sequence warns when only one armed alarm is left.
//

import Foundation
import Testing
@testable import sharedTimer

struct RunOutWarningTests {
    static let now = Date(timeIntervalSince1970: 1_798_300_000)

    /// Focus 25 min / Break 5 min, `loops` times, starting now.
    static func pomodoro(loops: Int, breakRings: Bool = true) -> SequenceInfo {
        SequenceInfo(phases: [
            SequencePhase(label: "Focus", duration: 25 * 60),
            SequencePhase(label: "Break", duration: 5 * 60, alarmEnabled: breakRings, vibrationEnabled: breakRings),
        ], loopCount: loops, phaseIndex: 0, loopIndex: 0)
    }

    static func window(_ sequence: SequenceInfo, limit: Int = AlarmController.sequenceWindow) -> [ScheduledPhase] {
        TimerPayload(id: "seq", label: "Focus", endDate: now.addingTimeInterval(25 * 60), duration: 25 * 60, sequence: sequence)
            .upcomingSequencePhases(limit: limit)
    }

    @Test func warnsWhenOneArmedAlarmIsLeft() {
        // 6 loops = 12 occurrences; the window holds 8.
        let sequence = Self.pomodoro(loops: 6)
        let window = Self.window(sequence)
        let covered = Set(window.map(\.globalIndex))
        let date = AlarmController.runOutWarningDate(window: window, covered: covered, sequence: sequence, now: Self.now)
        // At the end of the 7th occurrence, with only the 8th still armed.
        #expect(date == window[6].endDate)
    }

    @Test func noWarningWhenTheWindowHoldsTheWholeRun() {
        let sequence = Self.pomodoro(loops: 4)   // 8 occurrences
        let window = Self.window(sequence)
        #expect(AlarmController.runOutWarningDate(window: window, covered: Set(window.map(\.globalIndex)),
                                                  sequence: sequence, now: Self.now) == nil)
    }

    @Test func noWarningWhenNothingPastTheWindowRings() {
        // Quiet breaks and only quiet occurrences past the window: nothing to keep ringing.
        let quiet = SequenceInfo(phases: [
            SequencePhase(label: "Quiet", duration: 60, alarmEnabled: false, vibrationEnabled: false),
        ], loopCount: 20, phaseIndex: 0, loopIndex: 0)
        let window = Self.window(quiet)
        #expect(AlarmController.runOutWarningDate(window: window, covered: [], sequence: quiet, now: Self.now) == nil)
    }

    @Test func warnsFromTheAlarmsActuallyArmed() {
        // The limit stopped arming after three: warn when the third is the only one left.
        let sequence = Self.pomodoro(loops: 6)
        let window = Self.window(sequence)
        let covered = Set(window.prefix(3).map(\.globalIndex))
        #expect(AlarmController.runOutWarningDate(window: window, covered: covered, sequence: sequence, now: Self.now)
                == window[1].endDate)
        // One alarm or none: nothing to warn before.
        #expect(AlarmController.runOutWarningDate(window: window, covered: [window[0].globalIndex],
                                                  sequence: sequence, now: Self.now) == nil)
    }
}
