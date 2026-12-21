//
//  RederivedSequencesTests.swift
//  sharedTimerTests
//

import Foundation
import Testing
@testable import sharedTimer

/// `ContentView.rederivedSequences` replaced two copies of the same loop (onAppear and
/// the foreground handler). Pins what it moves, what it leaves alone, and the order.
struct RederivedSequencesTests {
    let now = ISO8601DateFormatter().date(from: "2027-03-10T10:00:00Z")!

    @Test func movesOnlySequencesAndRepeatsThatArePastTheirBoundary() throws {
        let plainDone = TimerPayload(id: "rd-plain", label: "Pasta", endDate: now.addingTimeInterval(-600), duration: 480)

        let phases = [SequencePhase(label: "Work", duration: 60), SequencePhase(label: "Rest", duration: 30)]
        let pastPhase = TimerPayload(id: "rd-seq-past", label: "Work", endDate: now.addingTimeInterval(-10), duration: 60,
                                     sequence: SequenceInfo(phases: phases, loopCount: 2, phaseIndex: 0, loopIndex: 0))
        let runningPhase = TimerPayload(id: "rd-seq-running", label: "Work", endDate: now.addingTimeInterval(40), duration: 60,
                                        sequence: SequenceInfo(phases: phases, loopCount: 2, phaseIndex: 0, loopIndex: 0))

        let anchor = ISO8601DateFormatter().date(from: "2026-01-05T09:00:00Z")!
        let yearlyPast = TimerPayload(id: "rd-annual", label: "Birthday", endDate: anchor, duration: 86400, kind: .countdown,
                                      recurrence: AnnualRecurrence(date: anchor, timeZone: .gmt))

        let input = [plainDone, pastPhase, runningPhase, yearlyPast]
        let result = ContentView.rederivedSequences(input, at: now)

        // Only the two past their boundary moved, in list order.
        #expect(result.moved.map(\.id) == ["rd-seq-past", "rd-annual"])
        #expect(result.timers.map(\.id) == input.map(\.id))

        // The sequence stepped to Rest, which ends 30 s after Work did.
        let stepped = try #require(result.timers.first { $0.id == "rd-seq-past" })
        #expect(stepped.sequence?.phaseIndex == 1)
        #expect(stepped.endDate == pastPhase.endDate.addingTimeInterval(30))
        #expect(stepped.label == "Rest")

        // The yearly countdown moved on to a later occurrence, exactly as advancedSequence says.
        let rolled = try #require(result.timers.first { $0.id == "rd-annual" })
        #expect(rolled.endDate > now)
        #expect(rolled.endDate == yearlyPast.advancedSequence(at: now).endDate)

        // A plain timer is never touched, finished or not; a phase still running isn't either.
        #expect(result.timers[0].endDate == plainDone.endDate)
        #expect(result.timers[2].endDate == runningPhase.endDate)
        #expect(result.timers[2].sequence?.phaseIndex == 0)
    }

    /// Alarms audit #1: a one-phase sequence on its last loop that runs out keeps its end
    /// and phase; it still moved (finished), or the old copy was re-armed while ringing.
    @Test func aOnePhaseSequenceThatRanOutMoves() throws {
        let plank = TimerPayload(id: "rd-plank", label: "Plank", endDate: now.addingTimeInterval(-5), duration: 60,
                                 sequence: SequenceInfo(phases: [SequencePhase(label: "Plank", duration: 60)], loopCount: 3,
                                                        phaseIndex: 0, loopIndex: 2))
        let result = ContentView.rederivedSequences([plank], at: now)
        #expect(result.moved.map(\.id) == ["rd-plank"])
        let done = try #require(result.timers.first)
        #expect(done.sequence?.loopIndex == 3)
    }

    @Test func nothingToMoveLeavesTheListAsItWas() {
        let plain = TimerPayload(id: "rd-only", label: "Tea", endDate: now.addingTimeInterval(120), duration: 180)
        let result = ContentView.rederivedSequences([plain], at: now)
        #expect(result.moved.isEmpty)
        #expect(result.timers.map(\.endDate) == [plain.endDate])
    }
}
