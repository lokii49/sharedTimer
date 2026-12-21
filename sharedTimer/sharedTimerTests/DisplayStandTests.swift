//
//  DisplayStandTests.swift
//  sharedTimerTests
//
//  Show on Screen's controls half on the open iPhone Duo (DisplayStandPane.swift):
//  which buttons each state gets.
//

import Foundation
import Testing
@testable import sharedTimer

struct DisplayStandTests {
    private let now = ISO8601DateFormatter().date(from: "2026-12-21T12:00:00Z")!
    private let phases = [SequencePhase(label: "Work", duration: 1500), SequencePhase(label: "Rest", duration: 300)]

    private func controls(_ payload: TimerPayload, readOnly: Bool = false, ringing: Bool = false,
                          acknowledged: Bool = false, at date: Date? = nil) -> DisplayStandControls {
        DisplayStandControls.make(payload, at: date ?? now, readOnly: readOnly, ringing: ringing, acknowledged: acknowledged)
    }

    @Test func eachStateGetsItsButtons() {
        let running = TimerPayload(id: "stand-run", label: "Pasta", endDate: now.addingTimeInterval(600), duration: 900)
        let paused = TimerPayload(id: "stand-pause", label: "Pasta", endDate: now.addingTimeInterval(600), duration: 900, pausedRemaining: 421)
        let sequence = TimerPayload(id: "stand-seq", label: "Work", endDate: now.addingTimeInterval(600), duration: 1500,
                                    sequence: SequenceInfo(phases: phases, loopCount: 2, phaseIndex: 0, loopIndex: 0))
        let start = now.addingTimeInterval(7200)
        let pending = TimerPayload(id: "stand-pending", label: "Work", endDate: start.addingTimeInterval(1500), duration: 1500,
                                   sequence: SequenceInfo(phases: phases, loopCount: 2, phaseIndex: 0, loopIndex: 0),
                                   scheduledStartDate: start)
        let ended = TimerPayload(id: "stand-end", label: "Pasta", endDate: now.addingTimeInterval(-12), duration: 900)
        let longAgo = TimerPayload(id: "stand-old", label: "Pasta", endDate: now.addingTimeInterval(-2 * 3600), duration: 900)
        let exhausted = TimerPayload(id: "stand-seq-done", label: "Work", endDate: now.addingTimeInterval(-30), duration: 1500,
                                     sequence: SequenceInfo(phases: phases, loopCount: 2, phaseIndex: 0, loopIndex: 2))

        let table: [(String, DisplayStandControls, DisplayStandControls)] = [
            ("running timer", controls(running), .live(isPaused: false, canExtend: true, canNext: false)),
            ("paused timer: Resume", controls(paused), .live(isPaused: true, canExtend: true, canNext: false)),
            ("sequence: Pause and Next, no +1:00", controls(sequence), .live(isPaused: false, canExtend: false, canNext: true)),
            ("scheduled sequence: nothing yet", controls(pending), .waiting),
            ("view-only share: no buttons", controls(running, readOnly: true), .viewOnly),
            ("view-only ringing: Stop only quiets this phone", controls(ended, readOnly: true, ringing: true), .finished(primary: .stop, canRepeat: false)),
            ("view-only overtime: Done, no Repeat", controls(ended, readOnly: true), .finished(primary: .done, canRepeat: false)),
            ("view-only, acknowledged: no buttons", controls(ended, readOnly: true, acknowledged: true), .viewOnly),
            ("ringing here: Stop", controls(ended, ringing: true), .finished(primary: .stop, canRepeat: true)),
            ("overtime counting: Done", controls(ended), .finished(primary: .done, canRepeat: true)),
            ("overtime acknowledged: Repeat only", controls(ended, acknowledged: true), .finished(primary: nil, canRepeat: true)),
            ("past the overtime hour: Repeat only", controls(longAgo), .finished(primary: nil, canRepeat: true)),
            ("a finished sequence repeats from the top", controls(exhausted), .finished(primary: nil, canRepeat: true)),
        ]
        for (name, got, want) in table {
            #expect(got == want, "\(name)")
        }
    }

    @Test func aSequenceMovesOnRatherThanFinishing() {
        // Its first phase ended 70 s ago: the controls follow the phase now running.
        let sequence = TimerPayload(id: "stand-seq-move", label: "Work", endDate: now.addingTimeInterval(-70), duration: 1500,
                                    sequence: SequenceInfo(phases: phases, loopCount: 2, phaseIndex: 0, loopIndex: 0))
        #expect(controls(sequence) == .live(isPaused: false, canExtend: false, canNext: true))
    }

    @Test func aPausedTimerAtZeroReadsFinished() {
        let pausedAtZero = TimerPayload(id: "stand-zero", label: "Pasta", endDate: now, duration: 900, pausedRemaining: 0)
        #expect(controls(pausedAtZero) == .finished(primary: nil, canRepeat: true))
    }
}
