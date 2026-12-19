//
//  TimerHistoryTests.swift
//  sharedTimerTests
//
//  The pure recording rules behind the on-device history (TimerHistory.swift).
//

import Foundation
import SwiftUI
import Testing
@testable import sharedTimer

struct TimerHistoryTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func timer(_ id: String, endsIn offset: TimeInterval, duration: TimeInterval = 300) -> TimerPayload {
        TimerPayload(id: id, label: "Pasta", endDate: now.addingTimeInterval(offset), duration: duration, kind: .timer)
    }

    /// History audit #1: a forgotten run, or one cleared away, isn't logged again while
    /// its finished timer is still stored; a later run of it is.
    @Test func forgottenAndClearedRunsStayGone() {
        let run = TimerHistory.endedRuns(stored: [timer("a", endsIn: -10)], lastSeen: [:], now: now)[0]
        let gone = [TimerHistory.Forgotten(timerID: "a", endedAt: run.endedAt.addingTimeInterval(0.4))]
        #expect(TimerHistory.isForgotten(run, forgotten: gone, clearedAt: nil))
        #expect(TimerHistory.isForgotten(run, forgotten: [], clearedAt: now))
        let later = TimerHistory.endedRuns(stored: [timer("a", endsIn: 100)], lastSeen: [:], now: now.addingTimeInterval(200))[0]
        #expect(!TimerHistory.isForgotten(later, forgotten: gone, clearedAt: now))
    }

    /// History audit #5: a timer deleted before its end (in Messages, app suspended)
    /// never ended; one deleted after its end did.
    @Test func aTimerDeletedBeforeItsEndIsNotLogged() {
        let seen = ["a": timer("a", endsIn: -10)]
        #expect(TimerHistory.endedRuns(stored: [], lastSeen: seen, now: now, deletedAt: ["a": now.addingTimeInterval(-60)]).isEmpty)
        #expect(TimerHistory.endedRuns(stored: [], lastSeen: seen, now: now, deletedAt: ["a": now.addingTimeInterval(-5)]).count == 1)
        #expect(TimerHistory.endedRuns(stored: [], lastSeen: seen, now: now).count == 1)
    }

    @Test func finishedTimerIsRecordedOnceAndRunningOneIsNot() {
        let runs = TimerHistory.endedRuns(stored: [timer("a", endsIn: -10), timer("b", endsIn: 60)], lastSeen: [:], now: now)
        #expect(runs.map(\.timerID) == ["a"])
        let first = TimerHistory.merged([], adding: runs, now: now)
        // A second scan (or a CloudKit echo of the same run) adds nothing.
        let second = TimerHistory.merged(first, adding: runs, now: now)
        #expect(first.count == 1 && second == first)
        #expect(second.first?.canRunAgain == true)
        #expect(second.first?.runAgainPayload()?.duration == 300)
    }

    @Test func runThatEndedThenRepeatedOrDeletedBeforeAScanIsStillRecorded() {
        let ended = timer("a", endsIn: -5)
        let repeated = timer("a", endsIn: 295)
        let repeatedRuns = TimerHistory.endedRuns(stored: [repeated], lastSeen: ["a": ended], now: now)
        #expect(repeatedRuns.count == 1 && repeatedRuns.first?.endedAt == ended.endDate)

        let deletedRuns = TimerHistory.endedRuns(stored: [], lastSeen: ["a": ended], now: now)
        #expect(deletedRuns.count == 1)
        // Deleted while still running: not a finished run.
        #expect(TimerHistory.endedRuns(stored: [], lastSeen: ["b": timer("b", endsIn: 60)], now: now).isEmpty)
    }

    /// Last seen running (ends at -100), then paused before that end by something
    /// that never triggered a scan here (Messages, the notification service): the old
    /// copy never finished. A change stamped after the end still records the run.
    @Test func changeMadeBeforeTheOldEndDoesNotLogAFalseFinish() {
        let seen = timer("a", endsIn: -100)
        var pausedEarly = seen.paused(at: now.addingTimeInterval(-150))
        pausedEarly.updatedAt = now.addingTimeInterval(-150)
        #expect(TimerHistory.endedRuns(stored: [pausedEarly], lastSeen: ["a": seen], now: now).isEmpty)
        var repeatedLater = timer("a", endsIn: 200)
        repeatedLater.updatedAt = now.addingTimeInterval(-50)
        #expect(TimerHistory.endedRuns(stored: [repeatedLater], lastSeen: ["a": seen], now: now).count == 1)
    }

    /// The clock rolls a repeating countdown on without touching `updatedAt`; the
    /// occurrence that just ended is still recorded (a regression in the rule above).
    @Test func occurrenceRolledOnByTheClockIsStillRecorded() {
        var daily = timer("d", endsIn: -5)
        daily.kind = .countdown
        daily.recurrence = AnnualRecurrence(date: daily.endDate, timeZone: .gmt, frequency: .daily)
        daily.updatedAt = now.addingTimeInterval(-3 * 86400)  // created days ago
        let rolled = daily.advancedSequence(at: now)
        #expect(rolled.endDate > daily.endDate)
        #expect(TimerHistory.endedRuns(stored: [rolled], lastSeen: ["d": daily], now: now).count == 1)
        // Extended before its end instead (not a rule date): no false finish.
        var extended = daily.extended(by: 600)
        extended.updatedAt = now.addingTimeInterval(-60)
        #expect(TimerHistory.endedRuns(stored: [extended], lastSeen: ["d": daily], now: now).isEmpty)
    }

    @Test func repeatingCountdownsAreTaggedByTheirFrequency() throws {
        var weekly = timer("w", endsIn: -10)
        weekly.kind = .countdown
        weekly.recurrence = AnnualRecurrence(date: weekly.endDate, timeZone: .gmt, frequency: .weekly)
        let entry = try #require(TimerHistory.endedRun(weekly, now: now))
        #expect(entry.yearly && entry.frequency == .weekly)
        #expect(entry.repeatTag == "Weekly")
        // Logged before 1.0.8: yearly with no frequency still reads "Yearly".
        var old = entry
        old.frequency = nil
        #expect(old.repeatTag == "Yearly")
    }

    @Test func sequenceIsRecordedOnlyWhenExhausted() {
        let phases = [SequencePhase(label: "Focus", duration: 60), SequencePhase(label: "Break", duration: 30)]
        let midway = TimerPayload(id: "s", label: "Focus", endDate: now.addingTimeInterval(-5), duration: 60, kind: .timer,
                                  sequence: SequenceInfo(phases: phases, loopCount: 2, phaseIndex: 0, loopIndex: 0))
        #expect(TimerHistory.endedRun(midway, now: now) == nil)  // advances into Break
        let done = TimerHistory.endedRun(midway, now: now.addingTimeInterval(1_000))
        #expect(done?.label == "Focus" && done?.length == 180)
        #expect(done?.sequence?.phaseIndex == 0 && done?.runAgainPayload()?.sequence?.phases == phases)
    }

    @Test func countdownsCannotRunAgainAndOldEntriesArePruned() {
        let countdown = TimerPayload(id: "c", label: "Trip", endDate: now.addingTimeInterval(-60), duration: 86_400, kind: .countdown)
        let entry = TimerHistory.endedRun(countdown, now: now)
        #expect(entry?.canRunAgain == false && entry?.runAgainPayload() == nil)

        let old = TimerHistory.endedRun(timer("o", endsIn: -TimerHistory.retention - 60), now: now)!
        let kept = TimerHistory.merged([old], adding: [entry!], now: now)
        #expect(kept.map(\.timerID) == ["c"])
    }

    @Test func historyListsWrittenBeforeNewFieldsStillDecode() throws {
        let json = Data(#"[{"timerID":"x","endedAt":0}]"#.utf8)
        let entries = try JSONDecoder().decode([TimerHistoryEntry].self, from: json)
        #expect(entries.first?.kind == .timer && entries.first?.sequence == nil)
    }
    /// A sequence run's row shows a "Sequence" pill. Its helper was named `tag`, which
    /// resolved to SwiftUI's `View.tag(_:)`: the row nested itself without end and History
    /// crashed with a stack overflow on the iPhone (1.0.9). Rendering it must finish.
    @MainActor @Test func aSequenceRunsRowRenders() throws {
        let sequence = TimerPayload.composeSequence(phases: [SequencePhase(label: "Work", duration: 30), SequencePhase(label: "Rest", duration: 30)], loopCount: 2)
        let entry = TimerHistoryEntry(sequence, endedAt: Date())
        #expect(entry.sequence != nil)
        let renderer = ImageRenderer(content: HistoryRow(entry: entry, action: nil).frame(width: 360))
        #expect(renderer.uiImage != nil)
    }
}

struct SequenceDescriberTests {
    @Test func draftsAreClampedToWhatASequenceMayHold() {
        let draft = SequenceDraft(phases: [
            PhaseDraft(label: "  Focus ", minutes: 25),
            PhaseDraft(label: "   ", minutes: 5),               // empty label: dropped
            PhaseDraft(label: "Break", minutes: 0),             // under 1 s: clamped up
            PhaseDraft(label: "Fast", minutes: 600_000)          // over a year: clamped down
        ], loopCount: 500)
        let result = SequenceDescriber.phases(from: draft)
        #expect(result.phases.map(\.label) == ["Focus", "Break", "Fast"])
        #expect(result.phases.map(\.duration) == [1500, 1, SequenceDescriber.maximumPhaseSeconds])
        #expect(result.loopCount == 99)
        #expect(SequenceDescriber.phases(from: SequenceDraft(phases: [], loopCount: 0)).loopCount == 1)
    }
}

struct OwnTimerSyncTests {
    @Test func syncedButUnsharedOwnerLinksAreNotShared() {
        let synced = CloudLink(timerID: "a", recordName: "a", zoneName: "SharedTimers", zoneOwnerName: "__defaultOwner__", isOwner: true, shareRecordName: nil)
        let owned = CloudLink(timerID: "b", recordName: "b", zoneName: "SharedTimers", zoneOwnerName: "__defaultOwner__", isOwner: true, shareRecordName: "share-b")
        let joined = CloudLink(timerID: "c", recordName: "c", zoneName: "SharedTimers", zoneOwnerName: "_abc", isOwner: false, shareRecordName: nil)
        #expect(!synced.isShared)
        #expect(owned.isShared)
        #expect(joined.isShared)
    }

}
