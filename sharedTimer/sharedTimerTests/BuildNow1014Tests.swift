//
//  BuildNow1014Tests.swift
//  sharedTimerTests
//
//  1.0.14 "build now" items (ROADMAP C1–C7) that have logic to pin.
//

import Foundation
import Testing
@testable import sharedTimer

struct BuildNow1014Tests {
    private func calendar(_ zone: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    private func date(_ calendar: Calendar, _ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    // MARK: C6 — "1 day before" is judged by the clock, like its fire date

    /// US clocks go forward on 2026-03-08. A countdown made at 9:30 the day before, to
    /// 10:00 that morning, is 23½ hours long, yet "1 day before" (10:00 the day before)
    /// is still ahead: the chip must be pickable and the reminder kept and planned.
    @Test func oneDayBeforeFitsARunShorterThan24HoursAcrossSpringForward() {
        let la = calendar("America/Los_Angeles")
        let now = date(la, 2026, 3, 7, 9, 30)
        let end = date(la, 2026, 3, 8, 10)
        let span = end.timeIntervalSince(now)
        #expect(span == 23.5 * 3_600)
        let trip = TimerPayload(id: "spring", label: "Trip", endDate: end, duration: span, kind: .countdown)
        #expect(TimerReminder.oneDay.fits(span: span, endingAt: end, calendar: la))
        #expect(TimerReminders.kept([.oneDay, .oneHour], for: trip, calendar: la) == [.oneDay, .oneHour])
        #expect(TimerReminder.oneDay.fireDate(for: trip, at: now, calendar: la) == date(la, 2026, 3, 7, 10))
    }

    /// US clocks go back on 2026-11-01. A countdown made at 10:30 the day before, to
    /// 10:00 that morning, is 24½ hours long, but 10:00 the day before has passed: the
    /// chip must be dimmed and the reminder dropped, never shown as if it will remind.
    @Test func oneDayBeforeDoesNotFitARunLongerThan24HoursAcrossFallBack() {
        let la = calendar("America/Los_Angeles")
        let now = date(la, 2026, 10, 31, 10, 30)
        let end = date(la, 2026, 11, 1, 10)
        let span = end.timeIntervalSince(now)
        #expect(span == 24.5 * 3_600)
        let trip = TimerPayload(id: "fall", label: "Trip", endDate: end, duration: span, kind: .countdown)
        #expect(!TimerReminder.oneDay.fits(span: span, endingAt: end, calendar: la))
        #expect(TimerReminders.kept([.oneDay, .oneHour], for: trip, calendar: la) == [.oneHour])
        #expect(TimerReminder.oneDay.fireDate(for: trip, at: now, calendar: la) == nil)
    }

    /// A repeating countdown still offers it when this occurrence is too close: the
    /// later occurrences are a year apart (1.0.13 B18), clock changes or not.
    @Test func aYearlyCountdownKeepsOneDayBeforeAcrossFallBack() {
        let la = calendar("America/Los_Angeles")
        let now = date(la, 2026, 10, 31, 10, 30)
        let end = date(la, 2026, 11, 1, 10)
        let span = end.timeIntervalSince(now)
        #expect(!TimerReminder.oneDay.fits(span: span, endingAt: end, calendar: la))
        #expect(TimerReminder.oneDay.fits(span: span, endingAt: end, repeating: .yearly, calendar: la))
        #expect(!TimerReminder.oneDay.fits(span: span, endingAt: end, repeating: .daily, calendar: la))
    }

    /// A daily countdown whose first occurrence is days away still offers it for that
    /// occurrence (it fires once): only this occurrence's clock and the period decide.
    @Test func aDailyCountdownDaysAwayStillOffersOneDayBefore() {
        let la = calendar("America/Los_Angeles")
        let now = date(la, 2026, 6, 7, 9)
        let end = date(la, 2026, 6, 10, 9)
        let span = end.timeIntervalSince(now)
        #expect(TimerReminder.oneDay.fits(span: span, endingAt: end, repeating: .daily, calendar: la))
        #expect(!TimerReminder.oneDay.fits(span: 3_600, endingAt: end, repeating: .daily, calendar: la))
    }

    /// Away from a clock change nothing moves: exactly 24 hours is still too close
    /// (the reminder would fire at the start), a second more fits.
    @Test func oneDayBeforeAwayFromAClockChangeIsStill24Hours() {
        let la = calendar("America/Los_Angeles")
        let end = date(la, 2026, 6, 10, 10)
        #expect(!TimerReminder.oneDay.fits(span: 86_400, endingAt: end, calendar: la))
        #expect(TimerReminder.oneDay.fits(span: 86_401, endingAt: end, calendar: la))
        // A timer's reminders don't look at the end date.
        #expect(TimerReminder.fiveMinutes.fits(span: 301, endingAt: end, calendar: la))
        #expect(!TimerReminder.fiveMinutes.fits(span: 300, endingAt: end, calendar: la))
    }
}

// MARK: C5 — Messages audit items with Shared logic

@Suite(.serialized)
struct MessagesAudit1014Tests {
    private let now = Date()

    private func timer(_ id: String, end: TimeInterval = 600, paused: Bool = false) -> TimerPayload {
        let payload = TimerPayload(id: id, label: "Pasta", endDate: now.addingTimeInterval(end), duration: 900, kind: .timer)
        return paused ? payload.paused(at: now) : payload
    }

    /// #1: an unchanged copy is left alone; a rename only updates its card; a new timer
    /// or a moved finish (extend, someone resuming a paused one) may request one.
    @Test func aPeekActsOnlyOnChangedCopiesAndRequestsCardsOnlyWhenNewOrMoved() {
        let same = timer("same"), moved = timer("moved"), renamed = timer("renamed"), fresh = timer("fresh")
        let paused = timer("resumed", paused: true)
        var renamedCopy = renamed
        renamedCopy.label = "Rice"
        let prior = ["same": same, "moved": moved, "renamed": renamed, "resumed": paused]
        let changes = CloudSyncController.pulledChanges([same, moved.extended(by: 60), renamedCopy, paused.resumed(), fresh], prior: prior)
        #expect(changes.map(\.payload.id) == ["moved", "renamed", "resumed", "fresh"])
        #expect(changes.map(\.requestsCard) == [true, false, true, true])
    }

    /// #3: a sequence phase that just ended rings while the view already shows the next
    /// phase (not expired). A reload with the same stored copy must not silence it; a
    /// pause, a moved finish or a Stop must.
    @Test func aReloadKeepsAPhaseAlertRingingUnlessTheFinishMovedOrWasStopped() {
        let phases = [SequencePhase(label: "Focus", kind: .timer, duration: 600, alarmEnabled: true, vibrationEnabled: true),
                      SequencePhase(label: "Break", kind: .timer, duration: 300, alarmEnabled: true, vibrationEnabled: true)]
        let started = TimerPayload.composeSequence(phases: phases, loopCount: 1)
        let next = started.advancedSequence(at: started.endDate.addingTimeInterval(1))
        #expect(!next.isExpired && next.sequence?.phaseIndex == 1)
        #expect(!TimerStore.shouldStopFinishLoop(shown: next, stored: next, acknowledged: false))
        #expect(TimerStore.shouldStopFinishLoop(shown: next, stored: next, acknowledged: true))
        #expect(TimerStore.shouldStopFinishLoop(shown: next, stored: next.paused(), acknowledged: false))
        #expect(TimerStore.shouldStopFinishLoop(shown: next, stored: next.extended(by: 60), acknowledged: false))
        // A plain timer extended elsewhere while ringing still stops, as before.
        let rang = timer("plain", end: -5)
        #expect(TimerStore.shouldStopFinishLoop(shown: rang, stored: rang.extended(by: 60), acknowledged: false))
        #expect(!TimerStore.shouldStopFinishLoop(shown: rang, stored: rang, acknowledged: false))
    }

    /// #8: Undo of a stopped, finished timer keeps it stopped.
    @Test func undoKeepsAFinishStopped() {
        let id = "audit-1014-undo-\(UUID().uuidString)"
        let done = timer(id, end: -30)
        TimerStore.save(done)
        TimerStore.acknowledgeFinish(id: id)
        defer { TimerStore.delete(id: id) }
        TimerStore.delete(id: id)
        #expect(!TimerStore.isFinishAcknowledged(id: id))
        TimerStore.restore(done, finishAcknowledged: true)
        #expect(TimerStore.isFinishAcknowledged(id: id))
        #expect(TimerStore.loadAll().contains { $0.id == id })
    }
}

/// Owner's calls of 2026-12-15 on the Messages audit.
struct MessagesDecisions1014Tests {
    /// #2: on accept, only a change made while the accept was in flight is pushed over the
    /// shared timer; a private copy changed before it loses.
    @Test func acceptKeepsOnlyAChangeMadeWhileItWasInFlight() {
        let now = Date()
        var shared = TimerPayload(id: "acc", label: "Shared", endDate: now.addingTimeInterval(600), duration: 900)
        shared.updatedAt = now.addingTimeInterval(-3600)
        let started = now.addingTimeInterval(-2)
        var before = shared.paused(at: now.addingTimeInterval(-60))
        before.updatedAt = now.addingTimeInterval(-60)
        #expect(before.hasChange(newerThan: shared))
        #expect(!before.keepsChangeMadeDuringAccept(over: shared, acceptStarted: started, wasOnShare: false))
        var during = shared.paused(at: now)
        during.updatedAt = now
        #expect(during.keepsChangeMadeDuringAccept(over: shared, acceptStarted: started, wasOnShare: false))
        // Already on the share (a re-tapped link): a newer change made earlier, e.g. a push
        // still in flight, is kept as before.
        #expect(before.keepsChangeMadeDuringAccept(over: shared, acceptStarted: started, wasOnShare: true))
        // Not newer than the record: never pushed, whenever it was made.
        var stale = shared
        stale.updatedAt = shared.updatedAt
        #expect(!stale.keepsChangeMadeDuringAccept(over: shared, acceptStarted: .distantPast, wasOnShare: false))
        #expect(!stale.keepsChangeMadeDuringAccept(over: shared, acceptStarted: .distantPast, wasOnShare: true))
    }

    /// #6: a Messages peek hands over only timers linked here; the app's pull and the
    /// notification service's peek take every copy, as before.
    @Test func aMessagesPeekHandsOverOnlyLinkedTimers() {
        #expect(CloudSyncController.handsOver(forMessages: true, linkedHere: true))
        #expect(!CloudSyncController.handsOver(forMessages: true, linkedHere: false))
        #expect(CloudSyncController.handsOver(forMessages: false, linkedHere: false))
        #expect(CloudSyncController.handsOver(forMessages: false, linkedHere: true))
    }

    /// #9: Delete in Messages. A known share asks "Delete for everyone?"; the person's own
    /// iCloud record asks "Delete everywhere?" only until the bubble's check has read
    /// their records (or offline); a participant or a local timer deletes plainly.
    @Test func messagesDeleteAsksOnlyWhileSharingIsUnknown() {
        typealias P = CloudSyncController.DeletePrompt
        #expect(CloudSyncController.deletePrompt(isOwner: true, isShared: true, linked: true, sharingChecked: false) == P.forEveryone)
        #expect(CloudSyncController.deletePrompt(isOwner: true, isShared: true, linked: true, sharingChecked: true) == P.forEveryone)
        #expect(CloudSyncController.deletePrompt(isOwner: true, isShared: false, linked: true, sharingChecked: false) == P.everywhere)
        #expect(CloudSyncController.deletePrompt(isOwner: true, isShared: false, linked: true, sharingChecked: true) == P.none)
        #expect(CloudSyncController.deletePrompt(isOwner: false, isShared: true, linked: true, sharingChecked: false) == P.none)
        #expect(CloudSyncController.deletePrompt(isOwner: false, isShared: false, linked: false, sharingChecked: false) == P.none)
    }

    /// A refused Messages change that had moved the finish: the reverted copy is the one
    /// the app's AlarmKit alarm was armed for, so that alarm covers it again.
    @Test func aRevertToTheArmedCopyGivesTheAlertBackToAlarmKit() {
        let now = Date()
        let armed = TimerPayload(id: "rev", label: "Pasta", endDate: now.addingTimeInterval(600), duration: 900)
        #expect(TimerStore.revertRestoresAlarmKitArmed(armedFor: armed, reverted: armed))
        // Server copy differs from what the alarm was armed for (changed elsewhere meanwhile).
        #expect(!TimerStore.revertRestoresAlarmKitArmed(armedFor: armed, reverted: armed.extended(by: 300)))
        #expect(!TimerStore.revertRestoresAlarmKitArmed(armedFor: armed, reverted: armed.paused(at: now)))
        // Nothing remembered: Messages keeps its own alert.
        #expect(!TimerStore.revertRestoresAlarmKitArmed(armedFor: nil, reverted: armed))
    }
}
