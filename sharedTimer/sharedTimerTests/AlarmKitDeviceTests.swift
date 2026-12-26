//
//  AlarmKitDeviceTests.swift
//  sharedTimerTests
//
//  Integration tests against the REAL AlarmManager — they schedule actual alarms and
//  read them back, so they only run where AlarmKit is authorized for this app (a
//  physical device where "Allow" was tapped once). Skipped on the simulator/CI.
//  Every test uses fresh UUID timer ids and awaits its own teardown.
//
//  What they can't check: anything visual (Live Activity / Dynamic Island timing,
//  the alert actually ringing, button taps) — see ROADMAP's Phase 6 device checks.
//

import AlarmKit
import AppIntents
import CloudKit
import UserNotifications
import Foundation
import Testing
@testable import sharedTimer

@Suite(.serialized, .enabled(if: AlarmManager.shared.authorizationState == .authorized))
final class AlarmKitDeviceTests {
    /// Every payload a test armed. Each test ends
    /// with `await tearDown()` — a `defer { Task { ... } }` isn't awaited and leaves
    /// real alarms scheduled on the device after the run.
    private var created: [TimerPayload] = []

    private func tearDown() async {
        for payload in created {
            NotificationScheduler.cancel(id: payload.id)
            if TimerStore.loadAll().contains(where: { $0.id == payload.id }) {
                TimerStore.delete(id: payload.id)
            }
            await AlarmController.cancelSequenceAlarms(for: payload)
            if let id = UUID(uuidString: payload.id) { try? AlarmManager.shared.cancel(id: id) }
            try? AlarmManager.shared.cancel(id: AlarmController.tvBackupID(for: payload.id))
            AlarmController.dropTVHold(id: payload.id)
        }
        created.removeAll()
    }

    private func alarmsByID() -> [UUID: Alarm] {
        Dictionary(((try? AlarmManager.shared.alarms) ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    /// `clear(_:)` is fire-and-forget through the per-id serializer — poll briefly.
    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<40 where !condition() {
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    /// Work 60s / Rest 30s, `loops` times, currently on occurrence `index`, phase
    /// ending at `end`.
    private func sequence(loops: Int, index: Int = 0, end: Date) -> TimerPayload {
        let phases = [SequencePhase(label: "Work", duration: 60), SequencePhase(label: "Rest", duration: 30)]
        let seq = SequenceInfo(phases: phases, loopCount: loops, phaseIndex: index % 2, loopIndex: index / 2)
        let phase = phases[index % 2]
        return TimerPayload(id: UUID().uuidString, label: phase.label, endDate: end, duration: phase.duration, kind: .timer, sequence: seq)
    }

    private func runOutWarningDate(_ id: String) async -> Date? {
        let warning = NotificationScheduler.runOutWarningID(id: id)
        let pending = await UNUserNotificationCenter.current().pendingNotificationRequests()
        return pending.first { $0.identifier == warning }.flatMap { ($0.trigger as? UNTimeIntervalNotificationTrigger)?.nextTriggerDate() }
    }

    /// 1.0.18 A6: a sequence longer than the 8-alarm window gets one "going quiet"
    /// notification at the end of its 7th armed occurrence; a re-arm moves it, a pause
    /// or the end of the run removes it, and a run the window covers gets none. Starts
    /// an hour out, so nothing rings.
    @MainActor
    @Test func runOutWarningFollowsTheAlarmWindow() async {
        let long = sequence(loops: 6, end: Date().addingTimeInterval(3600))   // 12 occurrences
        created.append(long)
        TimerStore.save(long)
        await AlarmController.rescheduleAwaiting(for: long)
        let window = long.upcomingSequencePhases(limit: AlarmController.sequenceWindow)
        let armed = window.filter { alarmsByID()[AlarmController.phaseAlarmID(timerID: long.id, globalIndex: $0.globalIndex)] != nil }
        #expect(armed.count == 8, "all 8 of the window armed")
        guard let first = await runOutWarningDate(long.id) else {
            Issue.record("the warning is pending")
            await tearDown()
            return
        }
        #expect(abs(first.timeIntervalSince(window[6].endDate)) < 3, "at the 7th occurrence's end: \(first) vs \(window[6].endDate)")

        // A re-arm after +5 min moves it with the window.
        let extended = long.extended(by: 300)
        TimerStore.save(extended)
        await AlarmController.rescheduleAwaiting(for: extended)
        let moved = await runOutWarningDate(long.id)
        #expect(moved.map { abs($0.timeIntervalSince(first) - 300) < 3 } == true, "moved by the extension: \(String(describing: moved))")

        // Paused: gone; resumed: back.
        let paused = extended.paused()
        TimerStore.save(paused)
        await AlarmController.rescheduleAwaiting(for: paused)
        #expect(await runOutWarningDate(long.id) == nil, "a paused sequence has no warning")
        let resumed = paused.resumed()
        TimerStore.save(resumed)
        await AlarmController.rescheduleAwaiting(for: resumed)
        #expect(await runOutWarningDate(long.id) != nil, "resuming plans it again")

        // The run ended (Cancel's exhausted snapshot): gone.
        var ended = resumed
        ended.sequence?.loopIndex = 6
        ended.sequence?.phaseIndex = 0
        TimerStore.save(ended)
        await AlarmController.rescheduleAwaiting(for: ended)
        #expect(await runOutWarningDate(long.id) == nil, "an ended sequence has no warning")

        // Deleted: gone (cancel covers it with the timer's other notifications).
        TimerStore.save(resumed)
        await AlarmController.rescheduleAwaiting(for: resumed)
        #expect(await runOutWarningDate(long.id) != nil)
        NotificationScheduler.cancel(id: resumed.id)
        #expect(await runOutWarningDate(long.id) == nil, "cancelling the timer's notifications removes it")

        // A run the window holds whole (4 loops = 8 occurrences): none.
        let short = sequence(loops: 4, end: Date().addingTimeInterval(3600))
        created.append(short)
        TimerStore.save(short)
        await AlarmController.rescheduleAwaiting(for: short)
        #expect(await runOutWarningDate(short.id) == nil, "a sequence the window covers gets no warning")
        await tearDown()
    }

    /// AL3: the tick advances a sequence the moment its phase ends and re-arms. AlarmKit
    /// can still list the ending phase's alarm as counting down then; cancelling it lost
    /// the alert. Vibrate-only (silent tone), so nothing sounds.
    @MainActor
    @Test func reArmAtThePhaseEndKeepsTheEndingAlert() async throws {
        let phases = [SequencePhase(label: "Zero crossing", duration: 5, alarmEnabled: false, vibrationEnabled: true),
                      SequencePhase(label: "After", duration: 120, alarmEnabled: false, vibrationEnabled: true)]
        let end = Date().addingTimeInterval(5)
        let payload = TimerPayload(id: UUID().uuidString, label: "Zero crossing", endDate: end, duration: 5,
                                   alarmEnabled: false, vibrationEnabled: true,
                                   sequence: SequenceInfo(phases: phases, loopCount: 1, phaseIndex: 0, loopIndex: 0))
        created.append(payload)
        TimerStore.save(payload)
        await AlarmController.rescheduleAwaiting(for: payload)
        let first = AlarmController.phaseAlarmID(timerID: payload.id, globalIndex: 0)
        #expect(alarmsByID()[first] != nil)
        try await Task.sleep(for: .seconds(end.timeIntervalSinceNow + 0.02))
        let advanced = payload.advancedSequence()
        #expect(advanced.sequence?.phaseIndex == 1)
        TimerStore.save(advanced)
        await AlarmController.rescheduleAwaiting(for: advanced)
        var rang = false
        for _ in 0..<30 {
            if alarmsByID()[first]?.state == .alerting { rang = true; break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        #expect(rang, "the ending phase's alert was cancelled by the re-arm")
        await tearDown()
    }

    private func phaseIDs(_ payload: TimerPayload, _ range: Range<Int>) -> [UUID] {
        range.map { AlarmController.phaseAlarmID(timerID: payload.id, globalIndex: $0) }
    }

    /// 1.0.11 audit: with the app open, the foreground ticks advance a sequence without
    /// re-arming while AlarmKit owns its alert, so past the 8 pre-armed occurrences
    /// nothing refilled the window and the sequence went silent from its 9th. Now
    /// `sequenceWindowRanOut` has the tick top the window up at every phase change
    /// (owner's call: a lock mid-sequence still leaves 8 armed), and the top-up adds
    /// only the one new occurrence — every kept alarm stays as it is.
    @Test func longSequenceWindowIsToppedUpAtEachPhaseChange() async {
        let start = sequence(loops: 6, end: Date().addingTimeInterval(60))  // 12 occurrences
        created.append(start)
        await AlarmController.rescheduleAwaiting(for: start)
        var alarms = alarmsByID()
        #expect(phaseIDs(start, 0..<8).allSatisfy { alarms[$0] != nil })
        #expect(phaseIDs(start, 8..<12).allSatisfy { alarms[$0] == nil })
        #expect(!AlarmController.sequenceWindowRanOut(for: start))

        // The clock moves it to occurrence 1 on the same date chain (as advancedSequence
        // does at the boundary): occurrence 8 now belongs in the window and has no alarm.
        let occurrences = start.upcomingSequencePhases(limit: 2)
        let onOne = start.materializingPhase(globalIndex: 1, startingAt: occurrences[1].endDate.addingTimeInterval(-occurrences[1].phase.duration))
        #expect(onOne.endDate == occurrences[1].endDate)
        #expect(AlarmController.sequenceWindowRanOut(for: onOne))
        let before = AlarmController.scheduledAlarmCount
        await AlarmController.rescheduleAwaiting(for: onOne)
        #expect(AlarmController.scheduledAlarmCount == before + 1, "only occurrence 8 is new; 1–7 are kept")
        alarms = alarmsByID()
        #expect(phaseIDs(start, 1..<9).allSatisfy { alarms[$0] != nil })
        #expect(!AlarmController.sequenceWindowRanOut(for: onOne))

        // With 8 or fewer left, everything is already armed: no re-arm at all.
        let near = start.upcomingSequencePhases(limit: 12)
        let onFour = start.materializingPhase(globalIndex: 4, startingAt: near[4].endDate.addingTimeInterval(-near[4].phase.duration))
        await AlarmController.rescheduleAwaiting(for: onFour)
        let onFive = start.materializingPhase(globalIndex: 5, startingAt: near[5].endDate.addingTimeInterval(-near[5].phase.duration))
        #expect(!AlarmController.sequenceWindowRanOut(for: onFive), "occurrences 5–11 are all armed")
        await tearDown()
    }

    /// When a pre-armed phase actually rings, not just how it's configured: AlarmKit's
    /// `.fixed` date with a countdown means the countdown's start on iOS 27 (it rang one
    /// whole phase late, 1.0.4–1.0.10), the fire date on iOS 26 — `countdownScheduleDate`.
    /// Rings two real 6-second alarms and stops them.
    @Test func prearmedPhaseRingsAtItsEnd() async {
        let length: TimeInterval = 6
        let phases = [SequencePhase(label: "Work", duration: length), SequencePhase(label: "Rest", duration: length)]
        let payload = TimerPayload(id: UUID().uuidString, label: "Work", endDate: Date().addingTimeInterval(length), duration: length, kind: .timer,
                                   sequence: SequenceInfo(phases: phases, loopCount: 1, phaseIndex: 0, loopIndex: 0))
        created.append(payload)
        await AlarmController.rescheduleAwaiting(for: payload)
        let next = AlarmController.phaseAlarmID(timerID: payload.id, globalIndex: 1)
        let secondEnd = payload.endDate.addingTimeInterval(length)
        var rangAt: Date?
        while rangAt == nil && Date() < secondEnd.addingTimeInterval(length + 4) {
            for alarm in (try? AlarmManager.shared.alarms) ?? [] where alarm.state == .alerting {
                if alarm.id == next { rangAt = Date() } else { try? AlarmManager.shared.stop(id: alarm.id) }
            }
            if rangAt == nil { try? await Task.sleep(for: .milliseconds(200)) }
        }
        try? AlarmManager.shared.stop(id: next)
        let offset = rangAt.map { $0.timeIntervalSince(secondEnd) }
        #expect(offset.map { abs($0) < 2 } == true, "phase 2 rang \(offset.map { String(format: "%+.1f", $0) } ?? "never") s from its end")
        await tearDown()
    }

    @Test func sequencePrearmsWindowOfEightWithFixedFuturePhases() async {
        let payload = sequence(loops: 6, end: Date().addingTimeInterval(60))  // 12 occurrences
        created.append(payload)

        await AlarmController.rescheduleAwaiting(for: payload)
        let alarms = alarmsByID()

        let window = payload.upcomingSequencePhases(limit: AlarmController.sequenceWindow)
        #expect(window.count == 8)
        for id in phaseIDs(payload, 0..<8) {
            #expect(alarms[id] != nil, "phase alarm missing")
        }
        for id in phaseIDs(payload, 8..<12) {
            #expect(alarms[id] == nil, "armed beyond the window")
        }

        // Current phase: plain countdown config, no fixed schedule.
        let current = alarms[AlarmController.phaseAlarmID(timerID: payload.id, globalIndex: 0)]
        #expect(current?.schedule == nil)
        #expect(abs((current?.countdownDuration?.preAlert ?? 0) - 60) < 2)

        // Future phases: .fixed(end_k) with a duration-long countdown before it.
        for occurrence in window.dropFirst() {
            let alarm = alarms[AlarmController.phaseAlarmID(timerID: payload.id, globalIndex: occurrence.globalIndex)]
            guard case .fixed(let date)? = alarm?.schedule else {
                Issue.record("occurrence \(occurrence.globalIndex) not .fixed: \(String(describing: alarm?.schedule))")
                continue
            }
            #expect(abs(date.timeIntervalSince(AlarmController.countdownScheduleDate(fireAt: occurrence.endDate, countdown: occurrence.phase.duration))) < 1)
            #expect(abs((alarm?.countdownDuration?.preAlert ?? 0) - occurrence.phase.duration) < 1)
            #expect(alarm?.state == .scheduled)
        }
        #expect(TimerStore.isAlarmKitArmed(id: payload.id))
        await tearDown()
    }

    /// The tones are IMA4-compressed .caf since 1.0.7 (4× smaller than PCM). AlarmKit
    /// must still accept each as a named sound; whether it *plays* is a listening check.
    @Test func everyBundledToneSchedulesAnAlarm() async {
        let previous = AlarmTone.selected
        for tone in AlarmTone.allCases {
            AlarmTone.selected = tone
            #expect(tone.url != nil, "\(tone) missing from the bundle")
            let payload = TimerPayload(label: "Tone \(tone.rawValue)", duration: 300, kind: .timer)
            created.append(payload)
            await AlarmController.rescheduleAwaiting(for: payload)
            #expect(alarmsByID()[UUID(uuidString: payload.id)!]?.state == .countdown, "\(tone) alarm not scheduled")
        }
        AlarmTone.selected = previous
        let vibrateOnly = TimerPayload(label: "Silent tone", duration: 300, kind: .timer, alarmEnabled: false, vibrationEnabled: true)
        created.append(vibrateOnly)
        await AlarmController.rescheduleAwaiting(for: vibrateOnly)
        #expect(alarmsByID()[UUID(uuidString: vibrateOnly.id)!]?.state == .countdown)
        await tearDown()
    }

    @Test func reschedulingUnchangedPlainTimerKeepsItsAlarm() async {
        var payload = TimerPayload(label: "Keep me", duration: 300, kind: .timer)
        created.append(payload)

        await AlarmController.rescheduleAwaiting(for: payload)
        let id = UUID(uuidString: payload.id)!
        #expect(alarmsByID()[id]?.state == .countdown)
        let afterFirst = AlarmController.scheduledAlarmCount

        // Launch / pull re-arm of the same timer: kept, not re-created.
        await AlarmController.rescheduleAwaiting(for: payload)
        #expect(AlarmController.scheduledAlarmCount == afterFirst)
        #expect(alarmsByID()[id]?.state == .countdown)
        #expect(TimerStore.isAlarmKitArmed(id: payload.id))

        // Extend moves the end: re-created.
        payload = payload.extended(by: 60)
        await AlarmController.rescheduleAwaiting(for: payload)
        #expect(AlarmController.scheduledAlarmCount == afterFirst + 1)

        // Rename changes the presentation signature: re-created.
        payload.label = "Renamed"
        await AlarmController.rescheduleAwaiting(for: payload)
        #expect(AlarmController.scheduledAlarmCount == afterFirst + 2)
        #expect(alarmsByID()[id]?.state == .countdown)
        await tearDown()
    }

    @Test func reschedulingUnchangedSequenceKeepsTheSameAlarmSet() async {
        let payload = sequence(loops: 3, end: Date().addingTimeInterval(60))
        created.append(payload)

        await AlarmController.rescheduleAwaiting(for: payload)
        let before = alarmsByID().filter { phaseIDs(payload, 0..<6).contains($0.key) }
        await AlarmController.rescheduleAwaiting(for: payload)
        let after = alarmsByID().filter { phaseIDs(payload, 0..<6).contains($0.key) }

        #expect(Set(before.keys) == Set(after.keys))
        #expect(before.count == 6)
        for (id, alarm) in before {
            #expect(after[id]?.schedule == alarm.schedule)
        }
        await tearDown()
    }

    @Test func nextFromTheCardCancelsTheSkippedPhaseAndRearmsTheRest() async {
        let start = Date()
        let payload = sequence(loops: 3, end: start.addingTimeInterval(60))
        created.append(payload)
        await AlarmController.rescheduleAwaiting(for: payload)
        #expect(alarmsByID()[AlarmController.phaseAlarmID(timerID: payload.id, globalIndex: 0)]?.state == .countdown)

        // "Next" tapped on the Live Activity mid-phase, through the real action path:
        // occurrence 0 is still counting down (not alerting), so it must go — on
        // device it lingered as a second Lock Screen card.
        TimerStore.save(payload)
        await LiveActivityActions.advanceSequence(timerID: payload.id, phaseIndex: 0)
        let onOne = try? #require(TimerStore.loadAll().first { $0.id == payload.id })
        #expect(onOne?.sequenceGlobalIndex == 1)
        guard let onOne else { await tearDown(); return }
        let alarms = alarmsByID()

        #expect(alarms[AlarmController.phaseAlarmID(timerID: payload.id, globalIndex: 0)] == nil, "skipped phase's alarm still armed")
        #expect(alarms[AlarmController.phaseAlarmID(timerID: payload.id, globalIndex: 1)]?.state == .countdown)
        let window = onOne.upcomingSequencePhases(limit: AlarmController.sequenceWindow)
        for occurrence in window.dropFirst() {
            let alarm = alarms[AlarmController.phaseAlarmID(timerID: payload.id, globalIndex: occurrence.globalIndex)]
            guard case .fixed(let date)? = alarm?.schedule else {
                Issue.record("occurrence \(occurrence.globalIndex) not re-armed")
                continue
            }
            #expect(abs(date.timeIntervalSince(AlarmController.countdownScheduleDate(fireAt: occurrence.endDate, countdown: occurrence.phase.duration))) < 1)
        }
        await tearDown()
    }

    @Test func pausedSequenceKeepsCurrentPausedAndDisarmsTheRest() async {
        let payload = sequence(loops: 2, end: Date().addingTimeInterval(60))
        created.append(payload)
        await AlarmController.rescheduleAwaiting(for: payload)
        #expect(alarmsByID()[AlarmController.phaseAlarmID(timerID: payload.id, globalIndex: 0)] != nil)

        // Pause keeps phase 0 alive in AlarmKit's paused state; only the pre-armed
        // future phases are dropped.
        await AlarmController.rescheduleAwaiting(for: payload.paused())
        let alarms = alarmsByID()
        #expect(alarms[AlarmController.phaseAlarmID(timerID: payload.id, globalIndex: 0)]?.state == .paused)
        for id in phaseIDs(payload, 1..<4) {
            #expect(alarms[id] == nil)
        }
        #expect(TimerStore.isAlarmKitArmed(id: payload.id))
        await tearDown()
    }

    /// 1.0.14 D4 B: the scheduled-sequence screen says "Its alarms are set" only when
    /// every occurrence of the run has its alarm now. Eight occurrences armed: true; one
    /// of them gone: false; nine occurrences (past the window): false; all quiet: false.
    @Test func scheduledRunSaysItsAlarmsAreSetOnlyWhenTheyAre() async {
        let start = Date().addingTimeInterval(600)
        let phases = [SequencePhase(label: "Work", duration: 60), SequencePhase(label: "Rest", duration: 30)]
        let eight = TimerPayload.composeSequence(phases: phases, loopCount: 4, startDate: start)
        created.append(eight)
        await AlarmController.rescheduleAwaiting(for: eight)
        #expect(AlarmController.coversWholeScheduledRun(eight))
        try? AlarmManager.shared.cancel(id: AlarmController.phaseAlarmID(timerID: eight.id, globalIndex: 5))
        #expect(!AlarmController.coversWholeScheduledRun(eight))

        let nine = TimerPayload.composeSequence(phases: phases + [SequencePhase(label: "Stretch", duration: 30)], loopCount: 3, startDate: start)
        created.append(nine)
        await AlarmController.rescheduleAwaiting(for: nine)
        #expect(TimerStore.isAlarmKitArmed(id: nine.id))
        #expect(!AlarmController.coversWholeScheduledRun(nine))

        let quietPhases = phases.map { SequencePhase(label: $0.label, duration: $0.duration, alarmEnabled: false, vibrationEnabled: false) }
        let quiet = TimerPayload.composeSequence(phases: quietPhases, loopCount: 2, startDate: start)
        created.append(quiet)
        await AlarmController.rescheduleAwaiting(for: quiet)
        #expect(!AlarmController.coversWholeScheduledRun(quiet))
        await tearDown()
    }

    @Test func pendingSequencePinsPhaseZeroToFixedEndDate() async {
        let start = Date().addingTimeInterval(600)
        let payload = TimerPayload.composeSequence(
            phases: [SequencePhase(label: "Work", duration: 60), SequencePhase(label: "Rest", duration: 30)],
            loopCount: 1, startDate: start
        )
        created.append(payload)
        await AlarmController.rescheduleAwaiting(for: payload)

        let first = alarmsByID()[AlarmController.phaseAlarmID(timerID: payload.id, globalIndex: 0)]
        guard case .fixed(let date)? = first?.schedule else {
            Issue.record("pending phase 0 not .fixed: \(String(describing: first?.schedule))")
            await tearDown()
            return
        }
        #expect(abs(date.timeIntervalSince(AlarmController.countdownScheduleDate(fireAt: start.addingTimeInterval(60), countdown: 60))) < 1)
        #expect(abs((first?.countdownDuration?.preAlert ?? 0) - 60) < 1)
        await tearDown()
    }

    /// Pause from a Live Activity/widget on a sequence whose stored phase already
    /// ended: the action must catch up to the running phase, not bail out as finished.
    @Test @MainActor func livePauseCatchesUpAMissedSequencePhase() async {
        var payload = TimerPayload.composeSequence(
            phases: [SequencePhase(label: "Work", duration: 60), SequencePhase(label: "Rest", duration: 600)],
            loopCount: 1
        )
        payload.endDate = Date().addingTimeInterval(-5)
        created.append(payload)
        TimerStore.save(payload)
        await LiveActivityActions.setPaused(timerID: payload.id, paused: true)
        let stored = TimerStore.loadAll().first { $0.id == payload.id }
        #expect(stored?.isPaused == true)
        #expect(stored?.sequence?.phaseIndex == 1)
        await tearDown()
    }

    @Test func clearAndEndSequenceRemoveEveryPhaseAlarm() async {
        let deleted = sequence(loops: 3, end: Date().addingTimeInterval(60))
        created.append(deleted)
        await AlarmController.rescheduleAwaiting(for: deleted)
        #expect(phaseIDs(deleted, 0..<6).allSatisfy { alarmsByID()[$0] != nil })
        AlarmController.clear(deleted)
        await waitUntil { phaseIDs(deleted, 0..<6).allSatisfy { alarmsByID()[$0] == nil } }
        #expect(phaseIDs(deleted, 0..<6).allSatisfy { alarmsByID()[$0] == nil })
        #expect(TimerStore.isAlarmKitArmed(id: deleted.id) == false)

        let ended = sequence(loops: 3, end: Date().addingTimeInterval(60))
        created.append(ended)
        await AlarmController.rescheduleAwaiting(for: ended)
        await AlarmController.cancelSequenceAlarms(for: ended)
        #expect(phaseIDs(ended, 0..<6).allSatisfy { alarmsByID()[$0] == nil })
        await tearDown()
    }

    @Test func legacySingleIDAlarmIsCancelledOnFirstSequenceReschedule() async {
        // A 1.0.3 build armed every sequence phase under the timer's own id.
        let payload = sequence(loops: 2, end: Date().addingTimeInterval(60))
        let legacyID = UUID(uuidString: payload.id)!
        created.append(payload)

        await AlarmController.rescheduleAwaiting(for: TimerPayload(id: payload.id, label: "Legacy", endDate: payload.endDate, duration: 60))
        #expect(alarmsByID()[legacyID] != nil, "setup: plain path should arm the legacy id")

        await AlarmController.rescheduleAwaiting(for: payload)
        let alarms = alarmsByID()
        #expect(alarms[legacyID] == nil)
        #expect(alarms[AlarmController.phaseAlarmID(timerID: payload.id, globalIndex: 0)] != nil)
        await tearDown()
    }

    @Test func plainTimerKeepsSingleLegacyIDAndRegistry() async {
        let payload = TimerPayload(label: "Plain", duration: 120)
        created.append(payload)
        let id = UUID(uuidString: payload.id)!
        await AlarmController.rescheduleAwaiting(for: payload)
        #expect(alarmsByID()[id] != nil)
        #expect(TimerStore.isAlarmKitArmed(id: payload.id))

        AlarmController.clear(id: payload.id)
        await waitUntil { alarmsByID()[id] == nil }
        #expect(alarmsByID()[id] == nil)
        #expect(TimerStore.isAlarmKitArmed(id: payload.id) == false)
        await tearDown()
    }

    @Test func pausingKeepsTheAlarmPausedAndResumeRearmsIt() async {
        let payload = TimerPayload(label: "Pause me", duration: 300)
        created.append(payload)
        let id = UUID(uuidString: payload.id)!
        await AlarmController.rescheduleAwaiting(for: payload)
        #expect(alarmsByID()[id]?.state == .countdown)

        // Paused: kept in AlarmKit's paused state (its Live Activity shows Resume),
        // not cancelled.
        let paused = payload.paused()
        await AlarmController.rescheduleAwaiting(for: paused)
        #expect(alarmsByID()[id]?.state == .paused)
        #expect(TimerStore.isAlarmKitArmed(id: payload.id))

        await AlarmController.rescheduleAwaiting(for: paused.resumed())
        #expect(alarmsByID()[id]?.state == .countdown)
        await tearDown()
    }

    @Test func extendingWhilePausedReplacesThePausedAlarmWithTheNewLength() async {
        let payload = TimerPayload(label: "Paused extend", duration: 300)
        created.append(payload)
        let id = UUID(uuidString: payload.id)!
        await AlarmController.rescheduleAwaiting(for: payload)
        let paused = payload.paused()
        await AlarmController.rescheduleAwaiting(for: paused)
        #expect(alarmsByID()[id]?.state == .paused)

        // +2 min while paused: still paused, and the alarm now counts the new time.
        let extended = paused.extended(by: 120)
        await AlarmController.rescheduleAwaiting(for: extended)
        let alarm = alarmsByID()[id]
        #expect(alarm?.state == .paused)
        #expect(abs((alarm?.countdownDuration?.preAlert ?? 0) - (extended.pausedRemaining ?? 0)) < 2)

        // Unchanged paused payload: left alone (same alarm, still paused).
        await AlarmController.rescheduleAwaiting(for: extended)
        #expect(alarmsByID()[id]?.state == .paused)

        await AlarmController.rescheduleAwaiting(for: extended.resumed())
        #expect(alarmsByID()[id]?.state == .countdown)
        await tearDown()
    }

    /// A Stop made on another device reaches this phone as a finished stored copy (the
    /// notification service or Messages saved it; neither can touch AlarmKit) while the
    /// alarm still counts toward the old end. That is not a panel Repeat: it must not be
    /// revived (which pushed "repeated" to everyone), and the stale alarm goes.
    @Test func reconcileRepeatIgnoresAnAlarmThatHasNotFiredYet() async {
        let payload = TimerPayload(label: "Remote stop", duration: 300)
        created.append(payload)
        TimerStore.save(payload)
        await AlarmController.rescheduleAwaiting(for: payload)
        let id = UUID(uuidString: payload.id)!
        #expect(alarmsByID()[id]?.state == .countdown)

        var stopped = payload
        stopped.endDate = Date()
        stopped.updatedAt = Date()
        TimerStore.save(stopped)
        var timers = [stopped]
        #expect(AlarmController.reconcileRepeat(into: &timers).isEmpty)
        #expect(timers[0].isFinished)
        await waitUntil { alarmsByID()[id] == nil }
        #expect(alarmsByID()[id] == nil)
        await tearDown()
    }

    /// The card still shows a running timer, but the store already says paused (a remote
    /// pause the notification service saved, which can't touch AlarmKit). Pause on the
    /// card used to be a silent no-op, leaving the alarm to ring at the old time.
    @Test func livePauseOnAStaleCardRealignsTheAlarm() async {
        let payload = TimerPayload(label: "Stale card", duration: 300)
        created.append(payload)
        TimerStore.save(payload)
        await AlarmController.rescheduleAwaiting(for: payload)
        let id = UUID(uuidString: payload.id)!
        #expect(alarmsByID()[id]?.state == .countdown)
        TimerStore.save(payload.paused())
        await LiveActivityActions.setPaused(timerID: payload.id, paused: true)
        #expect(alarmsByID()[id]?.state == .paused)
        await tearDown()
    }

    /// ✕ on the Live Activity / widget used to leave the heads-up reminders pending.
    @Test func liveStopDropsHeadsUpReminders() async {
        let payload = TimerPayload(label: "Reminder stop", duration: 1800)
        created.append(payload)
        TimerStore.save(payload)
        TimerReminders.set([.halfway, .fiveMinutes], for: payload.id)
        defer { TimerReminders.set([], for: payload.id) }
        await TimerArming.armAwaiting(payload)
        let prefix = "\(payload.id).reminder."
        func pending() async -> Int {
            await UNUserNotificationCenter.current().pendingNotificationRequests().filter { $0.identifier.hasPrefix(prefix) }.count
        }
        var tries = 0
        while await pending() == 0, tries < 30 { try? await Task.sleep(for: .milliseconds(100)); tries += 1 }
        #expect(await pending() == 2)
        await LiveActivityActions.stop(timerID: payload.id)
        tries = 0
        while await pending() > 0, tries < 30 { try? await Task.sleep(for: .milliseconds(100)); tries += 1 }
        #expect(await pending() == 0)
        await tearDown()
    }

    /// ▶ on the card of a timer that's gone (deleted in Messages): the tap clears the
    /// stray paused alarm instead of doing nothing.
    @Test func cardButtonOnADeletedTimerClearsItsAlarm() async {
        let payload = TimerPayload(label: "Gone card", duration: 600).paused()
        created.append(payload)
        TimerStore.save(payload)
        await AlarmController.rescheduleAwaiting(for: payload)
        let id = UUID(uuidString: payload.id)!
        #expect(alarmsByID()[id]?.state == .paused)
        TimerStore.delete(id: payload.id)
        await LiveActivityActions.setPaused(timerID: payload.id, paused: false)
        #expect(alarmsByID()[id] == nil)
        await tearDown()
    }

    /// Messages and the notification service drop heads-up reminders by prefix
    /// (`NotificationScheduler.cancelReminders`), without knowing the reminder kinds.
    @Test func extensionReminderCancelRemovesEveryKind() async {
        let payload = TimerPayload(label: "Ext reminders", duration: 1800)
        created.append(payload)
        TimerStore.save(payload)
        TimerReminders.set([.halfway, .fiveMinutes, .oneMinute], for: payload.id)
        defer { TimerReminders.set([], for: payload.id) }
        TimerReminders.sync(payload)
        let prefix = "\(payload.id).reminder."
        func pending() async -> Int {
            await UNUserNotificationCenter.current().pendingNotificationRequests().filter { $0.identifier.hasPrefix(prefix) }.count
        }
        var tries = 0
        while await pending() < 3, tries < 30 { try? await Task.sleep(for: .milliseconds(100)); tries += 1 }
        #expect(await pending() == 3)
        NotificationScheduler.cancelReminders(id: payload.id)
        tries = 0
        while await pending() > 0, tries < 30 { try? await Task.sleep(for: .milliseconds(100)); tries += 1 }
        #expect(await pending() == 0)
        await tearDown()
    }

    /// A paused alarm whose timer left the store (deleted in Messages, which can't
    /// reach AlarmKit) never fires or expires, so its Lock Screen card stays up. The
    /// launch sweep cancels it, and swaps a paused alarm whose stored timer is running
    /// for a counting-down one, while leaving every alarm a stored timer explains alone.
    /// Overtime ends after the full-screen alarm is dismissed (owner's call 2026-11-27):
    /// while it rings it isn't "dismissed"; after the system Stop (`AlarmManager.stop`,
    /// what the alert's Stop button does) it is.
    @Test func aStoppedFullScreenAlarmEndsTheOvertimeCount() async {
        let payload = TimerPayload(label: "Overtime stop test", duration: 3, alarmEnabled: true, vibrationEnabled: false)
        created.append(payload)
        TimerStore.save(payload)
        await AlarmController.rescheduleAwaiting(for: payload)
        let id = UUID(uuidString: payload.id)!
        #expect(TimerStore.isAlarmKitArmed(id: payload.id))
        guard await waitForRinging([id], seconds: 15) else {
            Issue.record("the alarm never rang")
            await tearDown()
            return
        }
        #expect(AlarmController.dismissedFinishes([payload]).isEmpty, "ringing is not dismissed")
        try? AlarmManager.shared.stop(id: id)
        await waitUntil { alarmsByID()[id] == nil }
        #expect(AlarmController.dismissedFinishes([payload]) == [payload.id])
        TimerStore.acknowledgeFinish(id: payload.id)
        #expect(AlarmController.dismissedFinishes([payload]).isEmpty, "acknowledged once")
        await tearDown()
    }

    /// N2 end to end: the test alarm really rings (then is stopped like the alert's
    /// Stop), and leaves no alarm and no stored timer behind.
    @Test func testAlarmRingsAndLeavesNothingBehind() async {
        #expect(await AlarmController.ringTestAlarm(in: 2) == .scheduled)
        let id = AlarmController.testAlarmID
        let rang = await waitForRinging([id], seconds: 15)
        #expect(rang, "the test alarm rang")
        try? AlarmManager.shared.stop(id: id)
        await waitUntil { alarmsByID()[id] == nil }
        #expect(alarmsByID()[id] == nil)
        #expect(!TimerStore.loadAll().contains { $0.id == AlarmController.testAlarmTimerID })
    }

    /// N2: Settings' "Test my alarm" arms a real AlarmKit alarm that belongs to no
    /// stored timer — and the stray sweep must leave it to ring. 60 s here and cancelled
    /// at once, so nothing rings during the run.
    @Test func testAlarmIsArmedAndSurvivesTheStraySweep() async {
        #expect(await AlarmController.ringTestAlarm(in: 60) == .scheduled)
        let id = AlarmController.testAlarmID
        #expect(alarmsByID()[id]?.state == .countdown)
        let cancelled = await AlarmController.cancelStrayAlarms()
        #expect(!cancelled.contains(id))
        #expect(alarmsByID()[id] != nil)
        #expect(!TimerStore.loadAll().contains { $0.id == AlarmController.testAlarmTimerID })
        try? AlarmManager.shared.cancel(id: id)
        #expect(alarmsByID()[id] == nil)
    }

    @Test func straySweepCancelsOrphanedAndStalePausedAlarms() async {
        let orphan = sequence(loops: 4, end: Date().addingTimeInterval(1500)).paused()
        created.append(orphan)
        TimerStore.save(orphan)
        await AlarmController.rescheduleAwaiting(for: orphan)
        let orphanID = AlarmController.phaseAlarmID(timerID: orphan.id, globalIndex: 0)
        #expect(alarmsByID()[orphanID]?.state == .paused)
        TimerStore.delete(id: orphan.id)  // what Messages' delete does — no AlarmKit

        let stale = TimerPayload(label: "Stale pause", duration: 300).paused()
        created.append(stale)
        let staleID = UUID(uuidString: stale.id)!
        TimerStore.save(stale)
        await AlarmController.rescheduleAwaiting(for: stale)
        #expect(alarmsByID()[staleID]?.state == .paused)
        TimerStore.save(stale.resumed())  // resumed elsewhere; this phone's alarm still paused

        let keptPaused = TimerPayload(label: "Kept pause", duration: 300).paused()
        let keptRunning = TimerPayload(label: "Kept running", duration: 300)
        let keptSequence = sequence(loops: 2, end: Date().addingTimeInterval(60))
        for payload in [keptPaused, keptRunning, keptSequence] {
            created.append(payload)
            TimerStore.save(payload)
            await AlarmController.rescheduleAwaiting(for: payload)
        }
        let keptSequenceIDs = phaseIDs(keptSequence, 0..<4).filter { alarmsByID()[$0] != nil }
        #expect(!keptSequenceIDs.isEmpty)

        let cancelled = await AlarmController.cancelStrayAlarms()
        #expect(cancelled.contains(orphanID))
        #expect(cancelled.contains(staleID))
        let alarms = alarmsByID()
        #expect(alarms[orphanID] == nil)
        // Its owner is running, so it's re-armed counting down rather than left bare.
        #expect(alarms[staleID]?.state == .countdown)
        #expect(TimerStore.isAlarmKitArmed(id: stale.id))
        #expect(alarms[UUID(uuidString: keptPaused.id)!]?.state == .paused)
        #expect(alarms[UUID(uuidString: keptRunning.id)!]?.state == .countdown)
        #expect(keptSequenceIDs.allSatisfy { alarms[$0] != nil })
        await tearDown()
    }

    /// Exercise the actual Siri intent entry points, including persistence and the
    /// awaited arming path, rather than calling AlarmController directly.
    /// What AlarmController last scheduled for `id` (title|alarmEnabled). Only written
    /// when an alarm is actually (re)scheduled, so a changed value proves re-creation.
    private func signature(_ id: UUID) -> String? {
        (UserDefaults(suiteName: "group.com.lokesh.sharedTimer")?.dictionary(forKey: "alarmPresentationSignature") as? [String: String])?[id.uuidString]
    }

    /// Changing the tone re-creates a sequence's kept alarms, current and pre-armed.
    @Test func toneChangeReachesKeptSequenceAlarms() async {
        let original = AlarmTone.selected
        let other = AlarmTone.allCases.first { $0 != original }!
        let payload = sequence(loops: 2, end: Date().addingTimeInterval(60))
        created.append(payload)
        await AlarmController.rescheduleAwaiting(for: payload)
        let ids = phaseIDs(payload, 0..<4)
        #expect(ids.allSatisfy { signature($0)?.hasSuffix("|\(original.rawValue)") == true })
        AlarmTone.selected = other
        await AlarmController.rescheduleAwaiting(for: payload)
        #expect(ids.allSatisfy { alarmsByID()[$0] != nil && signature($0)?.hasSuffix("|\(other.rawValue)") == true })
        AlarmTone.selected = original
        await tearDown()
    }

    /// A view-only share still gets its full-screen alarm (with an Open button instead
    /// of Repeat), and a permission change re-creates an alarm already armed.
    @Test func viewOnlyTimerStillArmsAndPermissionChangeRecreatesTheAlarm() async {
        let payload = TimerPayload(id: UUID().uuidString, label: "View only alarm", duration: 120)
        created.append(payload)
        await AlarmController.rescheduleAwaiting(for: payload)
        // A UUID-string timer id is its own alarm id (AlarmController.alarmID(for:)).
        let id = UUID(uuidString: payload.id)!
        #expect(alarmsByID()[id] != nil)
        #expect(signature(id)?.hasSuffix("|viewonly") == false)
        TimerStore.setReadOnly(id: payload.id, true)
        defer { TimerStore.setReadOnly(id: payload.id, false) }
        await AlarmController.rescheduleAwaiting(for: payload)
        #expect(alarmsByID()[id] != nil)
        #expect(signature(id)?.hasSuffix("|viewonly") == true)
        await tearDown()
    }

    @Test func editingAPausedTimerReplacesItsPausedAlarm() async {
        let payload = TimerPayload(label: "Edit paused", duration: 300)
        created.append(payload)
        let id = UUID(uuidString: payload.id)!
        await AlarmController.rescheduleAwaiting(for: payload)
        let paused = payload.paused()
        await AlarmController.rescheduleAwaiting(for: paused)
        #expect(alarmsByID()[id]?.state == .paused)
        #expect(signature(id) == "Edit paused|\(AlarmTone.selected.rawValue)")

        // Same paused time, new title and tone: the kept-paused path must not keep it.
        let edited = paused.edited(label: "Edited paused", alarmEnabled: false, vibrationEnabled: true)
        await AlarmController.rescheduleAwaiting(for: edited)
        #expect(alarmsByID()[id]?.state == .paused)
        #expect(signature(id) == "Edited paused|silent")
        #expect(abs((alarmsByID()[id]?.countdownDuration?.preAlert ?? 0) - (edited.pausedRemaining ?? 0)) < 2)
        await tearDown()
    }

    @Test func editingAnAnnualCountdownReplacesItsFixedAlarms() async {
        let payload = TimerPayload.composeAnnual(label: "Edit annual", targetDate: Date().addingTimeInterval(3600), timeZone: .gmt)
        created.append(payload)
        await AlarmController.rescheduleAwaiting(for: payload)
        let ids = payload.upcomingAnnualDates().map { AlarmController.annualAlarmID(timerID: payload.id, year: payload.recurrence!.year(of: $0)) }
        #expect(ids.allSatisfy { signature($0) == "Edit annual|\(AlarmTone.selected.rawValue)" })

        let renamed = payload.edited(label: "Renamed annual", alarmEnabled: true, vibrationEnabled: true, targetDate: payload.endDate)
        await AlarmController.rescheduleAwaiting(for: renamed)
        #expect(ids.allSatisfy { alarmsByID()[$0] != nil && signature($0) == "Renamed annual|\(AlarmTone.selected.rawValue)" })

        // Moving the date re-anchors both years at the new wall time.
        let moved = renamed.edited(label: "Renamed annual", alarmEnabled: true, vibrationEnabled: true, targetDate: Date().addingTimeInterval(7200))
        await AlarmController.rescheduleAwaiting(for: moved)
        let alarms = alarmsByID()
        for end in moved.upcomingAnnualDates() {
            let id = AlarmController.annualAlarmID(timerID: moved.id, year: moved.recurrence!.year(of: end))
            if case .fixed(let actual)? = alarms[id]?.schedule { #expect(abs(actual.timeIntervalSince(end)) < 1) }
            else { Issue.record("Moved annual alarm is not fixed to its new date") }
        }
        await tearDown()
    }

    @Test @MainActor func siriIntentsPauseExtendResumeAndReadRealAlarm() async {
        let payload = TimerPayload(label: "Siri integration", duration: 300)
        created.append(payload)
        do {
            let id = try #require(UUID(uuidString: payload.id))
            TimerStore.save(payload)
            await TimerArming.armAwaiting(payload)
            let selection = TimerChoice(id: payload.id, label: "Old cached name")
            var pause = PauseTimerIntent()
            pause.timer = selection
            _ = try await pause.perform()
            let paused = try #require(TimerStore.loadAll().first { $0.id == payload.id })
            #expect(paused.isPaused)
            #expect(paused.label == payload.label)
            #expect(alarmsByID()[id]?.state == .paused)
            let frozen = try #require(paused.pausedRemaining)

            // Repeating Pause must not reduce the frozen time or change the stamp.
            _ = try await pause.perform()
            let pausedAgain = try #require(TimerStore.loadAll().first { $0.id == payload.id })
            #expect(pausedAgain.pausedRemaining == frozen)
            #expect(pausedAgain.updatedAt == paused.updatedAt)

            var extend = ExtendTimerIntent()
            extend.timer = selection
            extend.minutes = 2
            _ = try await extend.perform()
            let extended = try #require(TimerStore.loadAll().first { $0.id == payload.id })
            #expect(extended.pausedRemaining == frozen + 120)
            #expect(alarmsByID()[id]?.state == .paused)
            #expect(abs((alarmsByID()[id]?.countdownDuration?.preAlert ?? 0) - (frozen + 120)) < 2)
            var remaining = GetTimerRemainingIntent()
            remaining.timer = selection
            let pausedResult = try await remaining.perform()
            #expect(pausedResult.value == frozen + 120)

            var resume = ResumeTimerIntent()
            resume.timer = selection
            _ = try await resume.perform()
            let running = try #require(TimerStore.loadAll().first { $0.id == payload.id })
            #expect(!running.isPaused)
            #expect(alarmsByID()[id]?.state == .countdown)
            #expect(TimerStore.isAlarmKitArmed(id: payload.id))
            let runningResult = try await remaining.perform()
            let seconds = try #require(runningResult.value)
            #expect(abs(seconds - (frozen + 120)) < 3)
        } catch {
            Issue.record(error)
        }
        await tearDown()
    }

    /// N3 through Siri: Remove Time moves the stored timer and re-arms the real alarm
    /// (paused and running), and refuses what it can't take.
    @Test @MainActor func siriRemoveTimeMovesTheRealAlarm() async {
        let payload = TimerPayload(label: "Siri remove", duration: 600)
        created.append(payload)
        do {
            let id = try #require(UUID(uuidString: payload.id))
            TimerStore.save(payload)
            await TimerArming.armAwaiting(payload)
            let selection = TimerChoice(id: payload.id, label: payload.label)
            var remove = RemoveTimeIntent()
            remove.timer = selection
            remove.minutes = 2
            _ = try await remove.perform()
            let shorter = try #require(TimerStore.loadAll().first { $0.id == payload.id })
            #expect(abs(shorter.endDate.timeIntervalSince(payload.endDate) + 120) < 1)
            #expect(alarmsByID()[id]?.state == .countdown)
            #expect(abs((alarmsByID()[id]?.countdownDuration?.preAlert ?? 0) - shorter.remaining) < 3)

            var pause = PauseTimerIntent()
            pause.timer = selection
            _ = try await pause.perform()
            let frozen = try #require(TimerStore.loadAll().first { $0.id == payload.id }?.pausedRemaining)
            remove.minutes = 1
            _ = try await remove.perform()
            let pausedShorter = try #require(TimerStore.loadAll().first { $0.id == payload.id })
            #expect(abs((pausedShorter.pausedRemaining ?? 0) - (frozen - 60)) < 1)
            #expect(alarmsByID()[id]?.state == .paused)

            remove.minutes = 60
            await #expect(throws: TimerIntentError.notEnoughTimeLeft) { _ = try await remove.perform() }
        } catch {
            Issue.record(error)
        }
        await tearDown()
    }

    @Test @MainActor func siriIntentCatchesUpSequenceAndRearmsFuturePhases() async {
        let phases = [SequencePhase(label: "Work", duration: 60), SequencePhase(label: "Rest", duration: 300)]
        let payload = TimerPayload(id: UUID().uuidString, label: "Work", endDate: Date().addingTimeInterval(-10), duration: 60, sequence: SequenceInfo(phases: phases, loopCount: 2, phaseIndex: 0, loopIndex: 0))
        created.append(payload)
        do {
            TimerStore.save(payload)
            let selection = TimerChoice(id: payload.id, label: "Work")
            var pause = PauseTimerIntent()
            pause.timer = selection
            _ = try await pause.perform()
            let paused = try #require(TimerStore.loadAll().first { $0.id == payload.id })
            #expect(paused.label == "Rest")
            #expect(paused.sequenceGlobalIndex == 1)
            #expect(paused.isPaused)
            let currentID = AlarmController.phaseAlarmID(timerID: payload.id, globalIndex: 1)
            #expect(alarmsByID()[currentID]?.state == .paused)
            for id in phaseIDs(payload, 2..<4) { #expect(alarmsByID()[id] == nil) }

            var resume = ResumeTimerIntent()
            resume.timer = selection
            _ = try await resume.perform()
            #expect(alarmsByID()[currentID]?.state == .countdown)
            for id in phaseIDs(payload, 2..<4) { #expect(alarmsByID()[id]?.state == .scheduled) }
            var extend = ExtendTimerIntent()
            extend.timer = selection
            extend.minutes = 1
            _ = try await extend.perform()
            let extended = try #require(TimerStore.loadAll().first { $0.id == payload.id })
            #expect(extended.sequenceGlobalIndex == 1)
            for occurrence in extended.upcomingSequencePhases(limit: 8).dropFirst() {
                let id = AlarmController.phaseAlarmID(timerID: payload.id, globalIndex: occurrence.globalIndex)
                guard case .fixed(let date)? = alarmsByID()[id]?.schedule else {
                    Issue.record("Future phase missing its fixed schedule")
                    continue
                }
                #expect(abs(date.timeIntervalSince(AlarmController.countdownScheduleDate(fireAt: occurrence.endDate, countdown: occurrence.phase.duration))) < 1)
            }
        } catch {
            Issue.record(error)
        }
        await tearDown()
    }

    @MainActor
    @Test func sharedSequenceLinkArmsReceiverWindowAndPauseClearsFuturePhases() async {
        let source = sequence(loops: 3, end: Date().addingTimeInterval(300))
        guard let received = TimerPayload.from(url: source.url()) else {
            Issue.record("Shared sequence link did not decode")
            return
        }
        created.append(received)
        TimerStore.save(received)
        await TimerArming.armAwaiting(received)
        #expect(received.sequence?.phases.count == 2)
        for id in phaseIDs(received, 0..<6) { #expect(alarmsByID()[id] != nil) }
        let paused = received.paused()
        TimerStore.save(paused)
        await TimerArming.armAwaiting(paused)
        #expect(alarmsByID()[AlarmController.phaseAlarmID(timerID: received.id, globalIndex: 0)]?.state == .paused)
        for id in phaseIDs(received, 1..<6) { #expect(alarmsByID()[id] == nil) }
        let resumed = paused.resumed()
        TimerStore.save(resumed)
        await TimerArming.armAwaiting(resumed)
        for id in phaseIDs(received, 0..<6) { #expect(alarmsByID()[id] != nil) }
        await tearDown()
    }

    @MainActor
    @Test func sharedSequenceCloudProjectionArmsCurrentAndFuturePhases() async {
        let source = sequence(loops: 3, index: 2, end: Date().addingTimeInterval(300))
        let record = CKRecord(recordType: "Timer", recordID: CKRecord.ID(recordName: source.id))
        CloudSyncController.applyFields(from: source, to: record)
        guard let received = CloudSyncController.makePayload(from: record) else {
            Issue.record("Shared sequence record did not decode")
            return
        }
        created.append(received)
        TimerStore.save(received)
        await TimerArming.armAwaiting(received)
        #expect(received.sequenceGlobalIndex == 2)
        for id in phaseIDs(received, 0..<2) { #expect(alarmsByID()[id] == nil) }
        for occurrence in received.upcomingSequencePhases(limit: 8).dropFirst() {
            let id = AlarmController.phaseAlarmID(timerID: received.id, globalIndex: occurrence.globalIndex)
            guard case .fixed(let date)? = alarmsByID()[id]?.schedule else {
                Issue.record("Shared future phase missing")
                continue
            }
            #expect(abs(date.timeIntervalSince(AlarmController.countdownScheduleDate(fireAt: occurrence.endDate, countdown: occurrence.phase.duration))) < 1)
        }
        await tearDown()
    }

    @MainActor
    @Test func mixedSharedSequenceUsesOneAlertPerPhase() async {
        let now = Date()
        let phases = [SequencePhase(label: "Quiet work", duration: 300, alarmEnabled: false, vibrationEnabled: false),
                      SequencePhase(label: "Rest", duration: 30, alarmEnabled: true, vibrationEnabled: false)]
        let payload = TimerPayload(id: UUID().uuidString, label: "Quiet work", endDate: now.addingTimeInterval(300), duration: 300,
                                   alarmEnabled: false, vibrationEnabled: false,
                                   sequence: SequenceInfo(phases: phases, loopCount: 2, phaseIndex: 0, loopIndex: 0))
        created.append(payload)
        TimerStore.save(payload)
        await AlarmController.rescheduleAwaiting(for: payload)
        #expect(alarmsByID()[AlarmController.phaseAlarmID(timerID: payload.id, globalIndex: 0)] == nil)
        #expect(alarmsByID()[AlarmController.phaseAlarmID(timerID: payload.id, globalIndex: 1)] != nil)
        #expect(alarmsByID()[AlarmController.phaseAlarmID(timerID: payload.id, globalIndex: 3)] != nil)
        #expect(TimerStore.isAlarmKitArmed(id: payload.id), "Extensions must preserve the main app's mixed alert window")
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        print("Mixed sequence notification authorization: \(settings.authorizationStatus.rawValue)")
        if settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional {
            var pending: [UNNotificationRequest] = []
            for _ in 0..<40 {
                pending = await center.pendingNotificationRequests().filter { ($0.content.userInfo["timerID"] as? String) == payload.id }
                if pending.count == 2 { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            #expect(Set(pending.compactMap { $0.content.userInfo["sequenceGlobalIndex"] as? Int }) == [0, 2])
        }
        NotificationScheduler.cancel(id: payload.id)
        await tearDown()
    }

    @MainActor
    @Test func remoteSequenceDeletionClearsAlarmsAfterPayloadWasRemoved() async {
        let payload = sequence(loops: 3, index: 2, end: Date().addingTimeInterval(300))
        created.append(payload)
        TimerStore.save(payload)
        await AlarmController.rescheduleAwaiting(for: payload)
        TimerStore.delete(id: payload.id) // e.g. the Messages extension received deletion first.
        AlarmController.clear(id: payload.id)
        let ids = phaseIDs(payload, 2..<6)
        await waitUntil { ids.allSatisfy { alarmsByID()[$0] == nil } }
        #expect(ids.allSatisfy { alarmsByID()[$0] == nil })
        await tearDown()
    }

    @MainActor
    @Test func sharedSequenceNextAndCancelPersistShareableMutations() async {
        let payload = sequence(loops: 3, end: Date().addingTimeInterval(300))
        created.append(payload)
        TimerStore.save(payload)
        await AlarmController.rescheduleAwaiting(for: payload)
        await LiveActivityActions.advanceSequence(timerID: payload.id, phaseIndex: 0)
        guard let next = TimerStore.loadAll().first(where: { $0.id == payload.id }) else {
            Issue.record("Next removed the shared sequence")
            await tearDown()
            return
        }
        #expect(next.sequenceGlobalIndex == 1)
        #expect(next.updatedAt != nil)
        #expect(TimerPayload.from(url: next.url())?.sequenceGlobalIndex == 1)
        await LiveActivityActions.endSequence(timerID: payload.id)
        guard let done = TimerStore.loadAll().first(where: { $0.id == payload.id }) else {
            Issue.record("Cancel removed the shared sequence")
            await tearDown()
            return
        }
        #expect(done.isFinished)
        #expect(done.sequence?.loopIndex == done.sequence?.loopCount)
        #expect(done.updatedAt! >= next.updatedAt!)
        #expect(!done.alarmEnabled && !done.vibrationEnabled)
        #expect(TimerPayload.from(url: done.url())?.isFinished == true)
        #expect(done.repeated().alarmEnabled)
        for id in phaseIDs(payload, 0..<6) { #expect(alarmsByID()[id] == nil) }
        await tearDown()
    }

    /// Removes alarms left behind by an earlier run of this suite (before teardown
    /// was awaited): anything AlarmKit holds for this app that no stored timer owns.
    @Test func annualCountdownPrearmsTwoFixedDatesWithoutLongCountdown() async {
        let payload = TimerPayload.composeAnnual(label: "Annual device test", targetDate: Date().addingTimeInterval(3600), timeZone: .gmt)
        created.append(payload)
        await AlarmController.rescheduleAwaiting(for: payload)
        let dates = payload.upcomingAnnualDates()
        let alarms = alarmsByID()
        for end in dates {
            let id = AlarmController.annualAlarmID(timerID: payload.id, year: payload.recurrence!.year(of: end))
            #expect(alarms[id] != nil)
            if case .fixed(let actual)? = alarms[id]?.schedule { #expect(abs(actual.timeIntervalSince(end)) < 1) }
            else { Issue.record("Annual alarm is not fixed to its occurrence date") }
            #expect(alarms[id]?.countdownDuration == nil)
        }
        #expect(TimerStore.isAlarmKitArmed(id: payload.id))
        await AlarmController.rescheduleAwaiting(for: payload)
        #expect(dates.allSatisfy { alarmsByID()[AlarmController.annualAlarmID(timerID: payload.id, year: payload.recurrence!.year(of: $0))] != nil })
        await tearDown()
    }

    @Test func pausingAnnualCountdownRemovesBothYearsAndResumeRestoresThem() async {
        let payload = TimerPayload.composeAnnual(label: "Annual pause test", targetDate: Date().addingTimeInterval(3600), timeZone: .gmt)
        created.append(payload)
        await AlarmController.rescheduleAwaiting(for: payload)
        let ids = payload.upcomingAnnualDates().map { AlarmController.annualAlarmID(timerID: payload.id, year: payload.recurrence!.year(of: $0)) }
        let paused = payload.paused()
        await AlarmController.rescheduleAwaiting(for: paused)
        #expect(ids.allSatisfy { alarmsByID()[$0] == nil })
        #expect(!TimerStore.isAlarmKitArmed(id: payload.id))
        await AlarmController.rescheduleAwaiting(for: paused.resumed())
        #expect(ids.allSatisfy { alarmsByID()[$0] != nil })
        await tearDown()
    }

    @Test @MainActor func nextAnnualIntentIsIdempotentAndStopSkipsToTheNextOccurrence() async {
        let payload = TimerPayload.composeAnnual(label: "Annual intent test", targetDate: Date().addingTimeInterval(3600), timeZone: .gmt)
        created.append(payload)
        TimerStore.save(payload)
        await AlarmController.rescheduleAwaiting(for: payload)
        let occurrenceEnd = payload.endDate.timeIntervalSince1970
        _ = try? await AdvanceAnnualCountdownIntent(timerID: payload.id, occurrenceEnd: occurrenceEnd).perform()
        let advanced = TimerStore.loadAll().first { $0.id == payload.id }
        #expect(advanced?.endDate == payload.recurrence!.nextDate(after: payload.endDate))
        #expect(advanced?.updatedAt ?? .distantPast >= payload.updatedAt!)
        #expect(TimerPayload.from(url: advanced?.url())?.recurrence == payload.recurrence)
        _ = try? await AdvanceAnnualCountdownIntent(timerID: payload.id, occurrenceEnd: occurrenceEnd).perform()
        #expect(TimerStore.loadAll().first { $0.id == payload.id }?.endDate == advanced?.endDate)
        // ✕ on a widget/card skips this occurrence and keeps the series (owner's call).
        await LiveActivityActions.stop(timerID: payload.id)
        let skipped = TimerStore.loadAll().first { $0.id == payload.id }
        #expect(skipped?.recurrence == payload.recurrence, "the series continues")
        #expect(skipped?.endDate == payload.recurrence!.nextDate(after: advanced!.endDate))
        #expect(skipped?.isFinished == false)
        await tearDown()
    }

    @Test func annualRemoteDeletionWorksAfterStoredPayloadIsGone() async {
        let payload = TimerPayload.composeAnnual(label: "Annual deletion test", targetDate: Date().addingTimeInterval(3600), timeZone: .gmt)
        created.append(payload)
        TimerStore.save(payload)
        await AlarmController.rescheduleAwaiting(for: payload)
        let ids = payload.upcomingAnnualDates().map { AlarmController.annualAlarmID(timerID: payload.id, year: payload.recurrence!.year(of: $0)) }
        TimerStore.delete(id: payload.id)
        AlarmController.clear(id: payload.id)
        await waitUntil { ids.allSatisfy { alarmsByID()[$0] == nil } }
        #expect(ids.allSatisfy { alarmsByID()[$0] == nil })
        await tearDown()
    }

    @Test func turningBothTogglesOffCancelsArmedAnnualAlarms() async {
        let payload = TimerPayload.composeAnnual(label: "Annual quiet edit test", targetDate: Date().addingTimeInterval(3600), timeZone: .gmt)
        created.append(payload)
        await AlarmController.rescheduleAwaiting(for: payload)
        let ids = payload.upcomingAnnualDates().map { AlarmController.annualAlarmID(timerID: payload.id, year: payload.recurrence!.year(of: $0)) }
        #expect(ids.allSatisfy { alarmsByID()[$0] != nil })
        let quiet = payload.edited(label: payload.label, alarmEnabled: false, vibrationEnabled: false, targetDate: payload.endDate)
        await AlarmController.rescheduleAwaiting(for: quiet)
        #expect(ids.allSatisfy { alarmsByID()[$0] == nil })
        #expect(!TimerStore.isAlarmKitArmed(id: payload.id))
        await tearDown()
    }

    /// The receiving side of a remote Stop: the synced payload has no recurrence, so it
    /// takes the plain path, which must still cancel the annual slots.
    @Test func remoteStopOfAnnualCountdownCancelsItsYearlyAlarms() async {
        let payload = TimerPayload.composeAnnual(label: "Annual remote stop test", targetDate: Date().addingTimeInterval(3600), timeZone: .gmt)
        created.append(payload)
        await AlarmController.rescheduleAwaiting(for: payload)
        let ids = payload.upcomingAnnualDates().map { AlarmController.annualAlarmID(timerID: payload.id, year: payload.recurrence!.year(of: $0)) }
        #expect(ids.allSatisfy { alarmsByID()[$0] != nil })
        var stopped = payload
        stopped.recurrence = nil
        stopped.endDate = Date()
        stopped.updatedAt = Date()
        await AlarmController.rescheduleAwaiting(for: stopped)
        #expect(ids.allSatisfy { alarmsByID()[$0] == nil })
        await tearDown()
    }

    @Test func extendingNewYearsEveDoesNotCollideWithNextOccurrence() async {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = .gmt
        let year = calendar.component(.year, from: Date()) + 1
        let target = calendar.date(from: DateComponents(year: year, month: 12, day: 31, hour: 23, minute: 59))!
        let payload = TimerPayload.composeAnnual(label: "Annual year boundary test", targetDate: target, timeZone: .gmt).extended(by: 120)
        created.append(payload)
        let dates = payload.upcomingAnnualDates()
        #expect(dates.count == 2)
        #expect(payload.recurrence!.year(of: dates[0]) == payload.recurrence!.year(of: dates[1]))
        await AlarmController.rescheduleAwaiting(for: payload)
        let alarms = alarmsByID()
        let ids = (0...1).map { AlarmController.annualAlarmID(timerID: payload.id, year: year + 1, slot: $0) }
        #expect(ids.allSatisfy { alarms[$0] != nil })
        for end in dates {
            #expect(ids.contains { id in
                guard case .fixed(let actual)? = alarms[id]?.schedule else { return false }
                return abs(actual.timeIntervalSince(end)) < 1
            })
        }
        await tearDown()
    }

    /// Slots alternate, so every second daily occurrence is current in slot 1 with the
    /// next one in slot 0. Extending it used to take slot 0 — tomorrow's — and leave
    /// tomorrow with neither an alarm nor a notification.
    @Test func extendingADailyRepeatKeepsTheNextOccurrenceArmed() async {
        let first = TimerPayload.composeAnnual(label: "Daily extend device test", targetDate: Date().addingTimeInterval(2 * 3600),
                                               timeZone: .gmt, frequency: .daily)
        created.append(first)
        await AlarmController.rescheduleAwaiting(for: first)          // d1 → slot 0, d2 → slot 1
        let dates = first.upcomingAnnualDates()
        #expect(dates.count == 2)
        var second = first
        second.endDate = dates[1]                                     // d1 has passed
        await AlarmController.rescheduleAwaiting(for: second)         // d2 stays, d3 → slot 0
        let next = second.upcomingAnnualDates()
        #expect(next.count == 2)
        let extended = second.extended(by: 300)
        await AlarmController.rescheduleAwaiting(for: extended)
        let fixed = alarmsByID().values.compactMap { alarm -> Date? in
            guard case .fixed(let date)? = alarm.schedule else { return nil }
            return date
        }
        #expect(fixed.contains { abs($0.timeIntervalSince(extended.endDate)) < 1 }, "the extended occurrence is armed")
        #expect(fixed.contains { abs($0.timeIntervalSince(next[1])) < 1 }, "the following day is still armed")
        await tearDown()
    }

    /// Cross-check X2: with Timer open, the tick re-arms a daily repeat at its zero
    /// crossing, when AlarmKit may still list the firing alarm as scheduled. Its slot was
    /// handed the next date and the alert cancelled. Vibrate-only (silent tone).
    @MainActor
    @Test func reArmAtARepeatsEndKeepsItsAlert() async throws {
        let end = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 + 6).rounded())
        let before = Set(alarmsByID().keys)
        let payload = TimerPayload.composeAnnual(label: "Repeat zero crossing", targetDate: end, timeZone: .gmt, frequency: .daily,
                                                 alarmEnabled: false, vibrationEnabled: true)
        created.append(payload)
        TimerStore.save(payload)
        await AlarmController.rescheduleAwaiting(for: payload)
        let firing = try #require(alarmsByID().first { _, alarm in
            if case .fixed(let date)? = alarm.schedule { return abs(date.timeIntervalSince(end)) < 1 }
            return false
        }?.key)
        try await Task.sleep(for: .seconds(end.timeIntervalSinceNow + 0.02))
        let advanced = payload.advancedSequence()
        #expect(advanced.endDate > end.addingTimeInterval(3600))
        TimerStore.save(advanced)
        await AlarmController.rescheduleAwaiting(for: advanced)
        var rang = false
        for _ in 0..<30 {
            if alarmsByID()[firing]?.state == .alerting { rang = true; break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        #expect(rang, "the repeat's alert was cancelled by the re-arm")
        // The next day is still armed.
        let fixed = alarmsByID().values.compactMap { alarm -> Date? in
            guard case .fixed(let date)? = alarm.schedule else { return nil }
            return date
        }
        #expect(fixed.contains { abs($0.timeIntervalSince(advanced.endDate)) < 1 })
        // Every alarm this test made (the repeat arms eight days ahead).
        for id in Set(alarmsByID().keys).subtracting(before) { try? AlarmManager.shared.cancel(id: id) }
        await tearDown()
    }

    // MARK: Buttons on a ringing alert (1.0.9)

    /// Waits up to `seconds` for one of `ids` to be ringing.
    private func waitForRinging(_ ids: [UUID], seconds: Int = 10) async -> Bool {
        for _ in 0..<(seconds * 10) {
            if ids.contains(where: { alarmsByID()[$0]?.state == .alerting }) { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    private func ringingSequence() async -> TimerPayload {
        let phases = [SequencePhase(label: "Ring fast test", duration: 2), SequencePhase(label: "Next phase test", duration: 300)]
        let payload = TimerPayload.composeSequence(phases: phases, loopCount: 1)
        created.append(payload)
        TimerStore.save(payload)
        await AlarmController.rescheduleAwaiting(for: payload)
        return payload
    }

    /// A10: a rename pulled while a plain timer rings re-arms it; that cancelled the
    /// alert. It keeps ringing now; a finish moved elsewhere (a Stop) still ends it.
    @Test func rearmingARingingTimerKeepsTheAlertUnlessTheFinishMoved() async {
        let payload = TimerPayload(id: UUID().uuidString, label: "Ring rename test", endDate: Date().addingTimeInterval(2), duration: 2)
        created.append(payload)
        TimerStore.save(payload)
        await AlarmController.rescheduleAwaiting(for: payload)
        let id = AlarmController.phaseAlarmIDs(timerID: payload.id, globalIndex: 0).last!
        #expect(await waitForRinging([id]))
        var renamed = payload
        renamed.label = "Ring rename test 2"
        await AlarmController.rescheduleAwaiting(for: renamed)
        #expect(alarmsByID()[id]?.state == .alerting, "a rename ended the ringing alert")
        // A Stop on this phone right at the ring (the finish unmoved) still silences it.
        TimerStore.acknowledgeFinish(id: payload.id)
        await AlarmController.rescheduleAwaiting(for: renamed)
        #expect(alarmsByID()[id]?.state != .alerting, "a Stop kept ringing")
        await AlarmController.rescheduleAwaiting(for: payload)  // not re-created ringing
        var stopped = renamed
        stopped.endDate = payload.endDate.addingTimeInterval(-30)  // a finish moved elsewhere
        await AlarmController.rescheduleAwaiting(for: stopped)
        #expect(alarmsByID()[id]?.state != .alerting, "a moved finish kept ringing")
        await tearDown()
    }

    /// Alarms audit #8: Repeat on the alert restarts the alarm's countdown while the
    /// stored copy still has the finish it rang for. A re-arm of that copy (a rename
    /// pulled from another phone) cancelled the new run.
    @Test func panelRepeatSurvivesARearmOfTheFinishedCopy() async {
        let payload = TimerPayload(id: UUID().uuidString, label: "Panel repeat test", endDate: Date().addingTimeInterval(2), duration: 30)
        created.append(payload)
        TimerStore.save(payload)
        await AlarmController.rescheduleAwaiting(for: payload)
        let id = AlarmController.phaseAlarmIDs(timerID: payload.id, globalIndex: 0).last!
        #expect(await waitForRinging([id]))
        try? AlarmManager.shared.countdown(id: id)  // what the alert's Repeat does
        // Past `justFired`'s 10 s after the end, so the zero-crossing guard can't be
        // what keeps it: only the panel-Repeat rule is tested (re-audit).
        try? await Task.sleep(for: .seconds(11))
        var renamed = payload
        renamed.label = "Panel repeat test 2"
        await AlarmController.rescheduleAwaiting(for: renamed)
        #expect(alarmsByID()[id]?.state == .countdown, "the Repeat's new run was cancelled by the re-arm")
        await tearDown()
    }

    /// Alarms audit #4: at the zero crossing AlarmKit can still list the alarm as
    /// counting down; a re-arm right then (a rename pulled as it ended) cancelled it and
    /// nothing rang. On the iPhone 14 Pro (iOS 27.2, 2026-12-19) AlarmKit already read
    /// `.alerting` by the time the re-arm looked, so this passes with the fix removed
    /// too: a guard, not proof of the fix (the other three here fail without theirs).
    @Test func aRearmJustAfterTheEndStillRings() async {
        let end = Date().addingTimeInterval(3)
        let payload = TimerPayload(id: UUID().uuidString, label: "Zero crossing test", endDate: end, duration: 3)
        created.append(payload)
        TimerStore.save(payload)
        await AlarmController.rescheduleAwaiting(for: payload)
        let id = AlarmController.phaseAlarmIDs(timerID: payload.id, globalIndex: 0).last!
        try? await Task.sleep(for: .seconds(end.timeIntervalSinceNow + 0.02))
        var renamed = payload
        renamed.label = "Zero crossing test 2"
        await AlarmController.rescheduleAwaiting(for: renamed)
        #expect(await waitForRinging([id], seconds: 4), "a re-arm at the end cancelled the alarm")
        await tearDown()
    }

    /// Re-audit, Watch #5: a Watch/Siri/Live Activity change on a timer deleted
    /// meanwhile arms nothing (it re-created the alarm the delete had just cleared).
    @Test func armingATimerDeletedMeanwhileLeavesNoAlarm() async {
        let payload = TimerPayload(id: UUID().uuidString, label: "Deleted meanwhile", endDate: Date().addingTimeInterval(600), duration: 600)
        created.append(payload)
        TimerStore.save(payload)
        TimerStore.delete(id: payload.id)
        let armed = await TimerArming.armIfStillStored(id: payload.id)
        #expect(!armed)
        #expect(alarmsByID()[AlarmController.phaseAlarmIDs(timerID: payload.id, globalIndex: 0).last!] == nil)
        await tearDown()
    }

    /// Probe (prints only): which change tokens the app on this phone keeps as files and
    /// which still sit in defaults (sync #7), after the app's own pull ran. The test host
    /// never pulls, so files here were written by the launched app.
    @Test func changeTokenFilesProbe() {
        let keys = CloudSyncController.storedTokenKeys().sorted()
        let defaults = UserDefaults(suiteName: "group.com.lokesh.sharedTimer")
        for key in keys {
            let inDefaults = defaults?.data(forKey: key) != nil
            let bytes = CloudSyncController.storedTokenData(key: key)?.count ?? 0
            print("TOKENPROBE \(key.hasPrefix("db") ? "db" : "zone") bytes=\(bytes) legacyDefaults=\(inDefaults)")
        }
        print("TOKENPROBE count=\(keys.count)")
    }

    /// Probe (prints only): the state AlarmKit reports a few hundredths after the end,
    /// the moment the zero-crossing guard (alarms audit #4) is for.
    @Test func zeroCrossingStateProbe() async {
        var seen: [String] = []
        for round in 0..<15 {
            let end = Date().addingTimeInterval(2)
            let payload = TimerPayload(id: UUID().uuidString, label: "Probe \(round)", endDate: end, duration: 2)
            created.append(payload)
            TimerStore.save(payload)
            await AlarmController.rescheduleAwaiting(for: payload)
            let id = AlarmController.phaseAlarmIDs(timerID: payload.id, globalIndex: 0).last!
            try? await Task.sleep(for: .seconds(end.timeIntervalSinceNow + 0.02))
            seen.append(alarmsByID()[id].map { "\($0.state)" } ?? "gone")
            try? AlarmManager.shared.cancel(id: id)
        }
        print("ZERO_CROSSING states=\(seen.joined(separator: ","))")
        await tearDown()
    }

    /// Alarms audit #1: a one-phase sequence that just ran out, re-armed from the copy
    /// still on its only phase (as the app opens), cancelled the final alert.
    @Test func aOnePhaseSequencesFinalAlertSurvivesARearm() async {
        let payload = TimerPayload.composeSequence(phases: [SequencePhase(label: "One phase test", duration: 2)], loopCount: 1)
        created.append(payload)
        TimerStore.save(payload)
        await AlarmController.rescheduleAwaiting(for: payload)
        let ids = AlarmController.phaseAlarmIDs(timerID: payload.id, globalIndex: 0)
        #expect(await waitForRinging(ids))
        await AlarmController.rescheduleAwaiting(for: payload)
        #expect(ids.contains { alarmsByID()[$0]?.state == .alerting }, "the final phase's alert was cancelled")
        await tearDown()
    }

    /// Alarms audit #3: a sequence copy a phase behind (a job that waited its turn)
    /// cancelled the ringing alert and every alarm after it; it's brought up to date
    /// first now, so the alert rings on and the next phase stays armed.
    @Test func aSequenceCopyAPhaseBehindKeepsTheAlertAndTheNextPhase() async {
        let payload = await ringingSequence()
        let first = AlarmController.phaseAlarmIDs(timerID: payload.id, globalIndex: 0)
        #expect(await waitForRinging(first))
        await AlarmController.rescheduleAwaiting(for: payload)  // still on phase 0
        #expect(first.contains { alarmsByID()[$0]?.state == .alerting }, "the ringing phase's alert was cancelled")
        let next = AlarmController.phaseAlarmIDs(timerID: payload.id, globalIndex: 1)
        #expect(next.contains { alarmsByID()[$0] != nil }, "the next phase lost its alarm")
        await tearDown()
    }

    /// A4: Repeat on the full-screen alert restarts AlarmKit's countdown at the tap. The
    /// app, opened later, revived the timer from the moment it opened, so its copy (and
    /// everyone it syncs to) ended late, and the re-arm moved the alarm late too.
    @Test func repeatOnTheAlertRevivesFromTheTapNotFromOpening() async {
        let payload = TimerPayload(id: UUID().uuidString, label: "Repeat late test", endDate: Date().addingTimeInterval(2), duration: 30)
        created.append(payload)
        TimerStore.save(payload)
        await AlarmController.rescheduleAwaiting(for: payload)
        let id = AlarmController.phaseAlarmIDs(timerID: payload.id, globalIndex: 0).last!
        #expect(await waitForRinging([id]))
        let tapped = Date()
        try? AlarmManager.shared.countdown(id: id)  // what the alert's Repeat does
        try? await Task.sleep(for: .seconds(5))    // the app opens a while later
        var timers = [payload]
        let revived = AlarmController.reconcileRepeat(into: &timers)
        #expect(revived == [payload.id])
        let offset = timers[0].endDate.timeIntervalSince(tapped.addingTimeInterval(30))
        #expect(abs(offset) < 1.5, "revived to end \(String(format: "%+.1f", offset)) s from the Repeat's own end")
        await tearDown()
    }

    /// A3: a daily repeat keeps a week of alarms ahead, so day three rings with Timer
    /// closed (two were armed before). Counted by fixed date, not by slot id.
    @Test func aDailyRepeatArmsAWeekAhead() async {
        let daily = TimerPayload.composeAnnual(label: "Daily window test", targetDate: Date().addingTimeInterval(600), frequency: .daily)
        created.append(daily)
        TimerStore.save(daily)
        await AlarmController.rescheduleAwaiting(for: daily)
        let ends = daily.upcomingAnnualDates(limit: 8)
        let fixed = alarmsByID().values.compactMap { alarm -> Date? in
            guard case .fixed(let date)? = alarm.schedule else { return nil }
            return date
        }
        let armed = ends.filter { end in fixed.contains { abs($0.timeIntervalSince(end)) < 1 } }.count
        print("DAILY_WINDOW armed=\(armed) of \(ends.count)")
        #expect(armed == 8)
        await tearDown()
        #expect(alarmsByID().keys.filter { AlarmController.annualAlarmIDs(timerID: daily.id, around: Date()).contains($0) }.isEmpty)
    }

    /// A3 capacity: with daily repeats holding eight alarms each, how many can the phone
    /// take, and does a plain timer still get its alarm once AlarmKit is full?
    @Test func dailyRepeatsAtAlarmKitCapacity() async {
        var dailies = 0
        var lastArmed = 8
        for i in 0..<40 {
            let daily = TimerPayload.composeAnnual(label: "Capacity daily \(i)", targetDate: Date().addingTimeInterval(3600 + Double(i) * 60), frequency: .daily)
            created.append(daily)
            TimerStore.save(daily)
            await AlarmController.rescheduleAwaiting(for: daily)
            let ids = Set(AlarmController.annualAlarmIDs(timerID: daily.id, around: Date()))
            lastArmed = alarmsByID().keys.filter { ids.contains($0) }.count
            dailies = i + 1
            if lastArmed < 8 { break }
        }
        let total = alarmsByID().count
        let timer = TimerPayload(label: "Capacity timer", duration: 300)
        created.append(timer)
        TimerStore.save(timer)
        await AlarmController.rescheduleAwaiting(for: timer)
        let timerArmed = alarmsByID().keys.contains { AlarmController.annualAlarmIDs(timerID: timer.id, around: Date()).last == $0 }
        let pending = await UNUserNotificationCenter.current().pendingNotificationRequests().filter { $0.identifier.hasPrefix(timer.id) }.count
        print("CAPACITY dailies=\(dailies) lastDailyArmed=\(lastArmed) totalAlarms=\(total) timerArmed=\(timerArmed) timerNotification=\(pending)")
        #expect(timerArmed || pending > 0, "a 5-minute timer got neither an alarm nor a notification")
        await tearDown()
    }

    /// A3 follow-up: quiet repeats plan up to eight notifications each, and iOS keeps 64
    /// pending per app, dropping the OLDEST added (seen: the 5-minute timer added first
    /// lost its notification to nine daily repeats). With the pending budget the timer
    /// keeps it, every repeat keeps at least two, and room is left for the next timer.
    @Test func aShortTimerKeepsItsNotificationPastSixtyFourPending() async {
        let center = UNUserNotificationCenter.current()
        // The timer goes first, so "keeps the soonest" and "drops the oldest request"
        // give different answers.
        let timer = TimerPayload(label: "Quiet five", duration: 300, alarmEnabled: false, vibrationEnabled: false)
        created.append(timer)
        await NotificationScheduler.scheduleAlertAwaiting(for: timer)
        var dailies: [TimerPayload] = []
        for i in 0..<9 {
            let daily = TimerPayload.composeAnnual(label: "Quiet daily \(i)", targetDate: Date().addingTimeInterval(7200 + Double(i) * 60),
                                                   frequency: .daily, alarmEnabled: false, vibrationEnabled: false)
            dailies.append(daily); created.append(daily)
            await NotificationScheduler.scheduleAlertAwaiting(for: daily)
        }
        let pending = await center.pendingNotificationRequests()
        let timerKept = pending.contains { $0.identifier == timer.id }
        let dates = pending.compactMap { ($0.trigger as? UNTimeIntervalNotificationTrigger)?.nextTriggerDate() ?? ($0.trigger as? UNCalendarNotificationTrigger)?.nextTriggerDate() }
        let latestKept = dates.max().map { Int($0.timeIntervalSinceNow / 86_400) } ?? -1
        let perDaily = dailies.map { d in pending.filter { $0.identifier.hasPrefix(d.id) }.count }
        print("NOTIF_CAP pending=\(pending.count) timerKept=\(timerKept) perDaily=\(perDaily) latestKeptDays=\(latestKept)")
        #expect(timerKept, "the 5-minute timer's notification was dropped")
        #expect(pending.count < 64, "nothing left free for a timer started next")
        #expect(perDaily.allSatisfy { $0 >= 2 })
        await tearDown()
    }

    /// B2: Repeat → Never in Edit leaves one alarm for the occurrence shown; the next
    /// occurrence's alarm goes. Never → Daily arms the next one too.
    @Test func editingRepeatRearmsTheFollowingOccurrence() async {
        let daily = TimerPayload.composeAnnual(label: "Repeat edit test", targetDate: Date().addingTimeInterval(600), frequency: .daily)
        created.append(daily)
        TimerStore.save(daily)
        await AlarmController.rescheduleAwaiting(for: daily)
        let plain = AlarmController.phaseAlarmIDs(timerID: daily.id, globalIndex: 0).last!
        func annualArmed() -> Int {
            let ids = Set(AlarmController.annualAlarmIDs(timerID: daily.id, around: Date()).filter { $0 != plain })
            return alarmsByID().keys.filter { ids.contains($0) }.count
        }
        #expect(annualArmed() == AnnualRecurrence.Frequency.daily.armedAhead)
        let never = daily.edited(label: daily.label, alarmEnabled: true, vibrationEnabled: true, repeatFrequency: .some(nil))
        TimerStore.save(never)
        await AlarmController.rescheduleAwaiting(for: never)
        #expect(annualArmed() == 0, "the next day's alarm is still armed")
        #expect(alarmsByID()[plain] != nil, "the shown occurrence lost its alarm")
        let again = never.edited(label: never.label, alarmEnabled: true, vibrationEnabled: true, repeatFrequency: .daily)
        TimerStore.save(again)
        await AlarmController.rescheduleAwaiting(for: again)
        #expect(annualArmed() == AnnualRecurrence.Frequency.daily.armedAhead)
        #expect(alarmsByID()[plain] == nil, "the one-off alarm stayed beside the repeating ones")
        await tearDown()
    }

    /// Next on the ringing phase alert, the stored copy still on that phase: the alert
    /// ends, the next phase starts and keeps its own alarm.
    @Test func nextOnARingingPhaseEndsTheAlert() async {
        let payload = await ringingSequence()
        let ringing = AlarmController.phaseAlarmID(timerID: payload.id, globalIndex: 0)
        #expect(await waitForRinging([ringing]))
        await LiveActivityActions.advanceSequence(timerID: payload.id, phaseIndex: 0)
        #expect(alarmsByID()[ringing]?.state != .alerting, "the tapped alert is gone")
        #expect(TimerStore.loadAll().first { $0.id == payload.id }?.sequenceGlobalIndex == 1)
        #expect(alarmsByID()[AlarmController.phaseAlarmID(timerID: payload.id, globalIndex: 1)] != nil, "the next phase is armed")
        await tearDown()
    }

    /// The reported case: the app in front had already stored the next phase (its tick
    /// advances without re-arming), so Next used to return at the "already past" guard
    /// and the alert stayed on screen.
    @Test func nextAfterTheAppAlreadyAdvancedStillEndsTheAlert() async {
        let payload = await ringingSequence()
        let ringing = AlarmController.phaseAlarmID(timerID: payload.id, globalIndex: 0)
        #expect(await waitForRinging([ringing]))
        let advanced = payload.advancedSequence()
        #expect(advanced.sequenceGlobalIndex == 1)
        TimerStore.save(advanced)  // what ContentView's tick stores, without re-arming
        await LiveActivityActions.advanceSequence(timerID: payload.id, phaseIndex: 0)
        #expect(alarmsByID()[ringing]?.state != .alerting, "the tapped alert is gone")
        #expect(TimerStore.loadAll().first { $0.id == payload.id }?.sequenceGlobalIndex == 1, "no second step")
        #expect(alarmsByID()[AlarmController.phaseAlarmID(timerID: payload.id, globalIndex: 1)] != nil, "the next phase's alarm untouched")
        await tearDown()
    }

    /// Next Year/Week/… on a ringing repeating countdown's alert ends that alert (the
    /// rollover keeps a ringing slot) and counts to the following occurrence.
    @Test func nextOccurrenceOnARingingAlertEndsIt() async {
        let payload = TimerPayload.composeAnnual(label: "Ring fast daily test", targetDate: Date().addingTimeInterval(3), timeZone: .current, frequency: .daily)
        created.append(payload)
        TimerStore.save(payload)
        await AlarmController.rescheduleAwaiting(for: payload)
        let slots = AlarmController.annualAlarmIDs(timerID: payload.id, around: payload.endDate)
        #expect(await waitForRinging(slots))
        await LiveActivityActions.advanceAnnual(timerID: payload.id, occurrenceEnd: payload.endDate.timeIntervalSince1970)
        #expect(!slots.contains { alarmsByID()[$0]?.state == .alerting }, "the ringing occurrence's alert is gone")
        #expect((TimerStore.loadAll().first { $0.id == payload.id }?.endDate ?? .distantPast) > Date().addingTimeInterval(3600), "counts to the next day")
        await tearDown()
    }

    /// Owner's call (2026-11-27): a person's change to the timer — here Pause on the next
    /// phase from its card — also ends the previous phase's alert still ringing.
    @Test func pausingTheNextPhaseEndsTheRingingAlert() async {
        let payload = await ringingSequence()
        let ringing = AlarmController.phaseAlarmID(timerID: payload.id, globalIndex: 0)
        #expect(await waitForRinging([ringing]))
        TimerStore.save(payload.advancedSequence())  // the app's tick moved on
        await LiveActivityActions.setPaused(timerID: payload.id, paused: true)
        #expect(alarmsByID()[ringing]?.state != .alerting, "the earlier alert ended")
        #expect(TimerStore.loadAll().first { $0.id == payload.id }?.isPaused == true)
        await tearDown()
    }

    /// Open on a view-only timer's alert ends the alert as the app opens.
    @Test func openOnARingingAlertEndsIt() async {
        let payload = TimerPayload(id: UUID().uuidString, label: "Ring fast open test", endDate: Date().addingTimeInterval(2), duration: 2)
        created.append(payload)
        TimerStore.save(payload)
        await AlarmController.rescheduleAwaiting(for: payload)
        let id = UUID(uuidString: payload.id)!
        #expect(await waitForRinging([id]))
        await LiveActivityActions.dismissAlert(timerID: payload.id)
        #expect(alarmsByID()[id]?.state != .alerting)
        await tearDown()
    }

    @Test func quietAnnualCountdownPrearmsBothNotificationDates() async {
        let payload = TimerPayload.composeAnnual(label: "Quiet annual device test", targetDate: Date().addingTimeInterval(3600),
                                                  timeZone: .gmt, alarmEnabled: false, vibrationEnabled: false)
        created.append(payload)
        await AlarmController.rescheduleAwaiting(for: payload)
        let center = UNUserNotificationCenter.current()
        var pending: [UNNotificationRequest] = []
        for _ in 0..<30 {
            pending = await center.pendingNotificationRequests().filter { $0.content.userInfo["timerID"] as? String == payload.id }
            if pending.count == 2 { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        #expect(pending.count == 2)
        #expect(!TimerStore.isAlarmKitArmed(id: payload.id))
        #expect(pending.allSatisfy { $0.content.userInfo["annualYear"] != nil })
        NotificationScheduler.cancel(id: payload.id)
        await tearDown()
    }

    @Test @MainActor func annualWidgetPauseAfterRolloverUsesNextAnniversary() async {
        let now = Date()
        let payload = TimerPayload.composeAnnual(label: "Annual widget rollover test", targetDate: now.addingTimeInterval(-3600),
                                                  timeZone: .gmt, at: now.addingTimeInterval(-7200))
        created.append(payload)
        TimerStore.save(payload)
        await LiveActivityActions.setPaused(timerID: payload.id, paused: true)
        let paused = TimerStore.loadAll().first { $0.id == payload.id }
        #expect(paused?.isPaused == true)
        #expect(paused?.pausedRemaining ?? 0 > 300 * 86400)
        #expect(paused?.recurrence == payload.recurrence)
        await LiveActivityActions.setPaused(timerID: payload.id, paused: false)
        let resumed = TimerStore.loadAll().first { $0.id == payload.id }
        #expect(resumed?.isPaused == false)
        #expect(TimerStore.isAlarmKitArmed(id: payload.id))
        await tearDown()
    }

    // MARK: - The TV sounds the finish (option B, 2026-12-12)

    private func backupFireDate(_ payload: TimerPayload) -> Date? {
        guard case .fixed(let date)? = alarmsByID()[AlarmController.tvBackupID(for: payload.id)]?.schedule else { return nil }
        return date
    }

    private func hasBuzzNotification(_ payload: TimerPayload) async -> Bool {
        await UNUserNotificationCenter.current().pendingNotificationRequests().contains {
            $0.content.userInfo["timerID"] as? String == payload.id
                && $0.content.categoryIdentifier == NotificationScheduler.vibrationFinishCategoryID
        }
    }

    /// The hand-off swaps the on-time alarm for a backup at end + 60 s and a buzz-only
    /// notification at the end, and a later re-arm (foreground, a pull) keeps all of it.
    @Test func tvHandOffArmsTheBackupAndARearmKeepsIt() async {
        let payload = TimerPayload(label: "TV hand-off", duration: 120, kind: .timer)
        created.append(payload)
        let onTime = UUID(uuidString: payload.id)!
        await AlarmController.rescheduleAwaiting(for: payload)
        #expect(alarmsByID()[onTime]?.state == .countdown)

        #expect(await AlarmController.holdForTV(payload))
        #expect(alarmsByID()[onTime] == nil)
        #expect(backupFireDate(payload).map { abs($0.timeIntervalSince(payload.endDate.addingTimeInterval(AlarmController.tvFinishWindow))) < 1 } == true)
        #expect(await hasBuzzNotification(payload))
        #expect(TimerStore.isAlarmKitArmed(id: payload.id))

        let count = AlarmController.scheduledAlarmCount
        await AlarmController.rescheduleAwaiting(for: payload)
        #expect(AlarmController.scheduledAlarmCount == count)
        #expect(backupFireDate(payload) != nil)
        #expect(alarmsByID()[onTime] == nil)
        await tearDown()
    }

    /// Extend, pause or the TV going away before the end: the backup goes and the
    /// on-time alarm comes back.
    @Test func tvHandOffUndoneByExtendPauseAndRelease() async {
        for change in ["extend", "pause", "release"] {
            let payload = TimerPayload(label: "TV \(change)", duration: 120, kind: .timer)
            created.append(payload)
            let onTime = UUID(uuidString: payload.id)!
            #expect(await AlarmController.holdForTV(payload))
            #expect(backupFireDate(payload) != nil)
            switch change {
            case "extend":
                let extended = payload.extended(by: 60)
                await AlarmController.rescheduleAwaiting(for: extended)
                #expect(alarmsByID()[onTime]?.state == .countdown, "\(change)")
            case "pause":
                await AlarmController.rescheduleAwaiting(for: payload.paused())
                #expect(alarmsByID()[onTime]?.state == .paused, "\(change)")
            default:
                await AlarmController.releaseTV(payload)
                #expect(alarmsByID()[onTime]?.state == .countdown, "\(change)")
            }
            #expect(backupFireDate(payload) == nil, "\(change)")
            #expect(!AlarmController.isHeldForTV(id: payload.id), "\(change)")
        }
        await tearDown()
    }

    /// After the end: a Stop (re-armed by the notification's Stop, the card, Done via
    /// the list tick) drops the backup; nobody stopping it keeps it through a re-arm
    /// even with no hold in this process (a relaunch during the minute).
    @Test func tvBackupAfterTheEndKeptUntilStopped() async {
        let payload = TimerPayload(id: UUID().uuidString, label: "TV finished", endDate: Date().addingTimeInterval(-5), duration: 60, kind: .timer)
        created.append(payload)
        #expect(await AlarmController.holdForTV(payload))
        #expect(backupFireDate(payload) != nil)
        #expect(!(await hasBuzzNotification(payload)))

        // Relaunch: no hold, the window still open, nobody stopped it → kept as is.
        AlarmController.dropTVHold(id: payload.id)
        let count = AlarmController.scheduledAlarmCount
        await AlarmController.rescheduleAwaiting(for: payload)
        #expect(AlarmController.scheduledAlarmCount == count)
        #expect(backupFireDate(payload) != nil)
        // Its finish isn't read as a dismissed alarm (that would silence the TV).
        #expect(AlarmController.dismissedFinishes([payload], at: Date()).isEmpty)

        // Done / the banner: acknowledged without a re-arm; the list tick drops it.
        TimerStore.acknowledgeFinish(id: payload.id)
        AlarmController.dropStoppedTVBackups([payload], at: Date())
        await waitUntil { backupFireDate(payload) == nil }
        #expect(backupFireDate(payload) == nil)
        await tearDown()
    }

    /// The TV went away after the hand-off but before the end: the on-time alarm comes
    /// back and rings at the end (not at +60 s).
    @Test func tvLostBeforeTheEndRingsAtTheEnd() async {
        let payload = TimerPayload(id: UUID().uuidString, label: "TV lost before", endDate: Date().addingTimeInterval(4), duration: 60, kind: .timer)
        created.append(payload)
        let onTime = UUID(uuidString: payload.id)!
        #expect(await AlarmController.holdForTV(payload))
        #expect(alarmsByID()[onTime] == nil)
        await AlarmController.releaseTV(payload)
        #expect(backupFireDate(payload) == nil)
        #expect(await waitForRinging([onTime], seconds: 10))
        await tearDown()
    }

    /// The TV went away during the minute: the phone rings now, not at +60 s.
    @Test func tvLostDuringTheMinuteRingsThePhoneNow() async {
        let payload = TimerPayload(id: UUID().uuidString, label: "TV lost", endDate: Date().addingTimeInterval(-3), duration: 60, kind: .timer)
        created.append(payload)
        #expect(await AlarmController.holdForTV(payload))
        let before = Date()
        await AlarmController.releaseTV(payload)
        let fire = backupFireDate(payload)
        // Cancelled at once: the check is the date it was set for, not the ring.
        try? AlarmManager.shared.cancel(id: AlarmController.tvBackupID(for: payload.id))
        #expect(fire.map { $0.timeIntervalSince(before) < 4 } == true, "fire \(String(describing: fire))")
        await tearDown()
    }

    /// A TV lost a moment before the end (caller still saw time left) rings now too:
    /// the decision is made on the timer's queue, from the clock.
    @Test func tvLostJustBeforeTheEndStillRingsNow() async {
        let payload = TimerPayload(id: UUID().uuidString, label: "TV lost early", endDate: Date().addingTimeInterval(0.5), duration: 60, kind: .timer)
        created.append(payload)
        #expect(await AlarmController.holdForTV(payload))
        try? await Task.sleep(for: .seconds(1))
        let before = Date()
        await AlarmController.releaseTV(payload)
        let fire = backupFireDate(payload)
        try? AlarmManager.shared.cancel(id: AlarmController.tvBackupID(for: payload.id))
        #expect(fire.map { $0.timeIntervalSince(before) < 4 } == true, "fire \(String(describing: fire))")
        await tearDown()
    }

    @Test func sweepStrayTestAlarms() async {
        var owned: Set<UUID> = []
        let stored = TimerStore.loadAll()
        let fixtureTitles: Set<String> = ["Annual device test", "Annual pause test", "Annual intent test", "Annual deletion test", "Annual year boundary test", "Quiet annual device test", "Annual quiet edit test", "Annual remote stop test"]
        let requests = await UNUserNotificationCenter.current().pendingNotificationRequests()
        let orphanedFixtures = requests.filter { request in
            guard fixtureTitles.contains(request.content.title), let id = request.content.userInfo["timerID"] as? String else { return false }
            return !stored.contains { $0.id == id }
        }
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: orphanedFixtures.map(\.identifier))
        for payload in stored {
            if let id = UUID(uuidString: payload.id) { owned.insert(id) }
            owned.insert(AlarmController.tvBackupID(for: payload.id))
            if payload.recurrence != nil {
                owned.formUnion((1...9998).flatMap { year in (0...1).map { AlarmController.annualAlarmID(timerID: payload.id, year: year, slot: $0) } })
            }
            if let seq = payload.sequence {
                let total = seq.phases.count * seq.loopCount
                owned.formUnion((0..<total).map { AlarmController.phaseAlarmID(timerID: payload.id, globalIndex: $0) })
            }
        }
        for alarm in (try? AlarmManager.shared.alarms) ?? [] where !owned.contains(alarm.id) {
            try? AlarmManager.shared.cancel(id: alarm.id)
        }
        #expect(((try? AlarmManager.shared.alarms) ?? []).allSatisfy { owned.contains($0.id) })
    }
}
