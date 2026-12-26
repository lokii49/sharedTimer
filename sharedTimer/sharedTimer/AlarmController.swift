//
//  AlarmController.swift
//  sharedTimer
//
//  AlarmKit bridge — MAIN APP TARGET ONLY. This deliberately breaks CLAUDE.md's
//  "shared logic lives in Shared/" rule: AlarmKit is unavailable in app
//  extensions, so sharedTimerClip and sharedTimerMessages cannot schedule an alarm at
//  all and stay on NotificationScheduler's local-notification path. Same "explicit call
//  at every mutation site, never folded into TimerStore" invariant as
//  CloudSyncController / WatchSyncController — and, like those, this file must never be
//  reachable from TimerStore.swift itself (TimerStore is compiled into the Widget).
//
//  Which alert mechanism a timer uses is decided here, by whether EITHER the "Alarm"
//  or "Vibrate" toggle is on (`AlarmController.ownsAlert`) — not by kind. Either toggle
//  on -> AlarmKit: full-screen through the silent switch and Focus, Stop / Repeat
//  panel, survives a force-quit, even locked. `alarmEnabled` picks the loud
//  `alarm.caf` loop; `vibrationEnabled` alone (alarm off) picks `vibration_silent.caf`
//  — a digitally-silent .caf of the same format/duration. AlarmKit's `sound:` param is
//  non-optional with no explicit "no sound" case (checked against the actual
//  AlertConfiguration.AlertSound API: only `.default`/`.named(_:)` exist), so silence
//  is smuggled in as a named asset rather than omitted — confirmed on a physical
//  device that AlarmKit's alert vibration isn't decoded from the audio waveform, same
//  as a regular notification's haptic: a silent asset still rings full-screen with
//  vibration and no audible tone. Both toggles off -> NotificationScheduler: a quiet,
//  standard-sound notification, no AlarmKit at all.
//
//  AlarmKit's own countdown Live Activity replaces the custom per-timer
//  TimerActivityAttributes Live Activity whenever AlarmKit owns the alert — call sites
//  only start the custom one when `!AlarmController.ownsAlert(for:)` (see
//  ContentView.armAlerts).
//

import ActivityKit
import AlarmKit
import AppIntents
import CryptoKit
import Foundation
import os
import SwiftUI

enum AlarmController {

    // MARK: - Authorization

    /// Denied in Settings: alarms fall back to a notification. The compose sheets and
    /// Settings say so — otherwise the "rings full-screen" footnote promised an alarm
    /// that never came.
    static var fullScreenAlarmsDenied: Bool {
        AlarmManager.shared.authorizationState == .denied
    }

    /// Fire-and-forget: ask up front so the permission prompt isn't racing a schedule
    /// call. Safe to call repeatedly.
    static func requestAuthorizationIfNeeded() {
        Task { _ = await ensureAuthorized() }
    }

    /// True when either toggle wants AlarmKit to own this payload's finish. Drives both
    /// `reschedule`'s routing and every call site that skips the custom Live Activity
    /// because AlarmKit runs its own (see ContentView.armAlerts and its mirrors in
    /// AppDelegate / WatchSyncController / TimerIntents).
    static func ownsAlert(for payload: TimerPayload) -> Bool {
        payload.alarmEnabled || payload.vibrationEnabled
    }

    /// True only when the app itself has to sound the finished-alarm loop: the alarm
    /// toggle is on but AlarmKit won't deliver it because permission isn't granted. An
    /// alarm AlarmKit is handling returns false — including one whose alarm the user
    /// already stopped from its panel, so re-opening the app doesn't re-bang. (`alarms`
    /// membership can't tell "never scheduled" from "scheduled then dismissed", so
    /// don't key on it.) A finish already stopped (`TimerStore.acknowledgeFinish` — the
    /// widget/Live Activity ✕, the in-app Stop) never sounds either.
    static func shouldSoundInAppAlarm(for payload: TimerPayload) -> Bool {
        guard payload.alarmEnabled, !TimerStore.isFinishAcknowledged(id: payload.id) else { return false }
        // A TV showing this timer sounds its finish (TVStream); the loop here would play
        // through the stream's session, on the TV, on top of it.
        if payload.sequence == nil, payload.recurrence == nil, tvShowing.withLock({ $0 }) == payload.id { return false }
        return AlarmManager.shared.authorizationState != .authorized
    }

    /// True only when the app itself has to vibrate: `vibrationEnabled` is on, and
    /// AlarmKit isn't already the sole owner of this alert. AlarmKit now owns it
    /// whenever authorized and `ownsAlert` is true (which it is here, since
    /// `vibrationEnabled` alone satisfies `ownsAlert`) — it rings full-screen (loud
    /// `alarm.caf` if the alarm toggle is also on, silent `vibration_silent.caf`
    /// otherwise) with its own system vibration, so spinning up `VibrationPlayer` too
    /// would double-buzz while it's ringing, and — the bug this guards against —
    /// re-buzz with a stale "Stop" banner every time the app is reopened after the user
    /// already dismissed AlarmKit's own panel (`checkForNewlyExpired` has no way to see
    /// "already resolved by AlarmKit", only "expired"). Only when AlarmKit is denied /
    /// unavailable does `VibrationPlayer` step in as the fallback loop, same spirit as
    /// `shouldSoundInAppAlarm`'s fallback.
    static func shouldVibrateInApp(for payload: TimerPayload) -> Bool {
        guard payload.vibrationEnabled, !TimerStore.isFinishAcknowledged(id: payload.id) else { return false }
        return AlarmManager.shared.authorizationState != .authorized
    }

    /// A finish notification arriving while the app is in front. The app keeps those
    /// silent (the in-app loop or AlarmKit sounds the finish), but with AlarmKit
    /// authorized the in-app loop is off, so an occurrence that fell back to a
    /// notification (AlarmKit at capacity or refusing it) finished in silence (audit
    /// 2026-12-17, A2). Shown with its sound only when it wanted a loud alert, nothing
    /// else sounds it (the in-app loop, a TV, an AlarmKit alarm of the same occurrence)
    /// and it wasn't stopped.
    static func presentsFallbackFinishInFront(loudness: String?, authorized: Bool, acknowledged: Bool, onTV: Bool, alarmKitHasIt: Bool) -> Bool {
        loudness != nil && authorized && !acknowledged && !onTV && !alarmKitHasIt
    }

    /// Reads `presentsFallbackFinishInFront`'s inputs for a delivered notification.
    static func presentsFallbackFinishInFront(userInfo: [AnyHashable: Any], at date: Date = Date()) -> Bool {
        guard let timerID = userInfo["timerID"] as? String else { return false }
        let ids: [UUID]
        if let index = userInfo["sequenceGlobalIndex"] as? Int {
            ids = phaseAlarmIDs(timerID: timerID, globalIndex: index)
        } else if userInfo["annualYear"] != nil {
            ids = annualAlarmIDs(timerID: timerID, around: date)
        } else {
            ids = [alarmID(for: timerID), tvBackupID(for: timerID)]
        }
        // An alarm of this occurrence: ringing, counting down to it, or set for about now
        // (alert-only yearly and pre-armed phase alarms can still read `.scheduled` at
        // the instant they fire).
        let listed = ((try? AlarmManager.shared.alarms) ?? []).filter { alarm in
            guard ids.contains(alarm.id) else { return false }
            if alarm.state == .alerting || alarm.state == .countdown { return true }
            guard let end = intendedEnd(for: alarm.id) else { return false }
            return abs(end.timeIntervalSince(date)) < 60
        }
        let onTV = isHeldForTV(id: timerID) || tvShowing.withLock({ $0 }) == timerID
        return presentsFallbackFinishInFront(loudness: userInfo[NotificationScheduler.finishLoudnessKey] as? String,
                                             authorized: AlarmManager.shared.authorizationState == .authorized,
                                             acknowledged: TimerStore.isFinishAcknowledged(id: timerID),
                                             onTV: onTV, alarmKitHasIt: !listed.isEmpty)
    }

    // MARK: - Permission changes

    /// The AlarmKit permission seen at the last check (App Group). A change in Settings
    /// left every timer armed for the old answer: denied → allowed kept plain
    /// notifications (and the in-app loop went quiet), allowed → denied left timers with
    /// no notification at all if the system dropped their alarms (A2).
    private static let lastAuthorizationKey = "alarmKitLastAuthorization"

    static func authorizationChanged(last: String?, current: String) -> Bool {
        last != nil && last != current
    }

    /// Records the current permission and says whether it differs from the last one seen.
    /// Never under XCTest (the suites share the App Group with the real app on a device).
    static func authorizationChangedSinceLastCheck() -> Bool {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return false }
        let current: String
        switch AlarmManager.shared.authorizationState {
        case .authorized: current = "authorized"
        case .denied: current = "denied"
        default: current = "notDetermined"
        }
        let last = appGroup?.string(forKey: lastAuthorizationKey)
        appGroup?.set(current, forKey: lastAuthorizationKey)
        return authorizationChanged(last: last, current: current)
    }

    /// Runs `onChange` whenever the permission changes while the app runs (the system may
    /// instead suspend or relaunch it; the foreground check covers that).
    static func watchAuthorization(_ onChange: @escaping @MainActor () -> Void) async {
        for await _ in AlarmManager.shared.authorizationUpdates {
            if authorizationChangedSinceLastCheck() { await onChange() }
        }
    }

    /// True only when AlarmKit is actually presenting its own interactive alert for
    /// this payload right now — `ownsAlert` alone isn't enough, since it stays true
    /// even when AlarmKit is denied/unavailable and `reschedule` fell back to
    /// `NotificationScheduler` (a plain notification, nothing interactive to protect).
    /// Callers that re-derive a just-finished sequence payload on a live tick
    /// (`ContentView.checkForNewlyExpired`, `TimerDetailView`'s own tick) persist the
    /// advance but skip `reschedule` while this is true. Back when every phase shared
    /// one alarm id, rescheduling there cancelled AlarmKit's just-presented alert out
    /// from under the user within about a second (confirmed on device). Per-phase ids
    /// make that structurally impossible now (only indices >= the new current one are
    /// cancelled), but the following phases are already pre-armed anyway, so the tick
    /// keeps its hands off AlarmKit entirely while an alert is up.
    static func alarmKitOwnsAlert(for payload: TimerPayload) -> Bool {
        ownsAlert(for: payload) && AlarmManager.shared.authorizationState == .authorized
    }

    /// Whether this phone runs the custom Live Activity for `payload`: both toggles off,
    /// or a toggle on with AlarmKit *denied* (the alert falls back to a notification,
    /// and there was no card at all). Every place that starts, updates or ends the custom
    /// card decides by this, so the two cards never show together. Not when AlarmKit is
    /// `.notDetermined`: the permission prompt runs inside the queued reschedule, so a
    /// card started now would sit beside AlarmKit's once the person taps Allow. Not
    /// covered: a denial at that prompt (card from the next arm) and AlarmKit authorized
    /// but at capacity (only known after scheduling).
    static func usesCustomCard(for payload: TimerPayload) -> Bool {
        usesCustomCard(ownsAlert: ownsAlert(for: payload), authorization: AlarmManager.shared.authorizationState)
    }

    static func usesCustomCard(ownsAlert: Bool, authorization: AlarmManager.AuthorizationState) -> Bool {
        !ownsAlert || authorization == .denied
    }

    /// A sequence phase with a toggle on gets AlarmKit's card, so the custom card of a
    /// quiet phase before it stops there — except once AlarmKit is denied, when the
    /// custom card is the only one (`usesCustomCard`, alerts F7).
    static var ringingPhasesGetAlarmKitCard: Bool {
        AlarmManager.shared.authorizationState != .denied
    }

    /// For the foreground ticks that advance a sequence without re-arming while AlarmKit
    /// owns its alert: true when any occurrence a fresh reschedule would arm (the next
    /// `sequenceWindow` that should ring) has no alarm. Without this a longer sequence
    /// went silent from its 9th occurrence while the app stayed open — the warm
    /// foreground refill never ran, since the tick had already stored the advanced copy.
    /// Checking the whole window (not only when it runs out) tops it up at every phase
    /// change, so locking the phone mid-sequence still leaves 8 occurrences armed — the
    /// app can't run while locked (owner's call, 2026-11-29). With 8 or fewer left, all
    /// are armed and nothing changes. Re-arming is safe with an alert up: an earlier
    /// occurrence still ringing is never cancelled, and kept alarms aren't re-created
    /// (performSequenceReschedule).
    static func sequenceWindowRanOut(for advanced: TimerPayload) -> Bool {
        guard advanced.sequence != nil, !advanced.isPaused, advanced.remaining > 0,
              AlarmManager.shared.authorizationState == .authorized else { return false }
        let ringing = advanced.upcomingSequencePhases(limit: sequenceWindow).filter { occurrence in
            ownsAlert(for: advanced.materializingPhase(globalIndex: occurrence.globalIndex, startingAt: occurrence.endDate.addingTimeInterval(-occurrence.phase.duration)))
        }
        guard !ringing.isEmpty else { return false }
        let armed = Set(((try? AlarmManager.shared.alarms) ?? []).map(\.id))
        return ringing.contains { !armed.contains(phaseAlarmID(timerID: advanced.id, globalIndex: $0.globalIndex)) }
    }

    /// For a scheduled sequence's detail screen (1.0.14 D4 B): true only when every
    /// occurrence of the whole run fits the pre-armed window, the stored flag says
    /// AlarmKit took it, and every ringing occurrence really has its alarm now. Anything
    /// less (a longer run, quiet phases only, AlarmKit refused or full) says nothing,
    /// rather than promise a ring that depends on Timer opening again.
    static func coversWholeScheduledRun(_ payload: TimerPayload) -> Bool {
        guard let sequence = payload.sequence, payload.isPending(),
              sequence.phases.count * max(1, sequence.loopCount) <= sequenceWindow,
              sequence.phases.contains(where: { $0.alarmEnabled || $0.vibrationEnabled }),
              AlarmManager.shared.authorizationState == .authorized,
              TimerStore.isAlarmKitArmed(id: payload.id) else { return false }
        return !sequenceWindowRanOut(for: payload)
    }

    @discardableResult
    private static func ensureAuthorized() async -> Bool {
        let manager = AlarmManager.shared
        switch manager.authorizationState {
        case .authorized:
            return true
        case .denied:
            return false
        case .notDetermined:
            return (try? await manager.requestAuthorization()) == .authorized
        @unknown default:
            return false
        }
    }

    // MARK: - Scheduling

    /// Cancels any existing alert (AlarmKit alarm + local notification) for this timer,
    /// then schedules the right one for its current state. Safe from any thread and
    /// safe to call repeatedly — work is serialized per timer id, in call order (see
    /// `enqueue`). Nothing is dropped: every call runs, chained after the previous one.
    static func reschedule(for payload: TimerPayload) {
        // Cancel the notification synchronously so a .timer that just switched away
        // from the notification path can't leave a stale one armed.
        NotificationScheduler.cancel(id: payload.id)
        enqueue(payload.id) { await performReschedule(for: payload) }
    }

    /// Awaitable core of `reschedule`, for a caller that must not return before the
    /// (re)scheduling has actually completed — `AdvanceSequenceIntent` and the start
    /// intents. `reschedule`'s normal callers are fire-and-forget on purpose: the app
    /// process stays alive regardless, so the per-id-serialized `enqueue` Task is free
    /// to finish on its own time. An intent's `perform()` has no such guarantee — the
    /// system may tear down its execution the instant `perform()` returns, and calling
    /// the fire-and-forget `reschedule` and returning immediately gave
    /// `AlarmManager.schedule()` no reliable chance to actually run (confirmed on
    /// device: tapping "Next" on a sequence phase's alert never armed the next phase).
    /// Goes through the same per-id serializer as `reschedule` and awaits its turn, so
    /// a sequence's multi-alarm reschedule can't interleave with a concurrent
    /// foreground one for the same id. A `LiveActivityIntent` runs in-process, so when
    /// the app is foreground this is the *same* process as `ContentView` (see
    /// `AdvanceSequenceIntent`'s own `.externalTimerStoreChange` post).
    static func rescheduleAwaiting(for payload: TimerPayload) async {
        NotificationScheduler.cancel(id: payload.id)
        await Serializer.shared.runAndWait(payload.id) { await performReschedule(for: payload) }
    }

    private static func performReschedule(for payload: TimerPayload) async {
        // Again inside the queue: the caller's synchronous cancel can run before an
        // earlier queued job schedules its notification, which then outlived a later
        // pause or delete.
        NotificationScheduler.cancel(id: payload.id)
        if payload.recurrence != nil {
            await performAnnualReschedule(for: payload)
            return
        }
        if payload.sequence != nil {
            await performSequenceReschedule(for: payload)
            return
        }
        if await armTVFinish(payload) { return }
        if payload.isPaused, payload.remaining > 0, ownsAlert(for: payload), await armPaused(payload, id: alarmID(for: payload.id)) {
            TimerStore.setAlarmKitArmed(id: payload.id, true)
            return
        }
        // Already counting down to this exact end with the same title/tone: keep it.
        // Launch (`onAppear`) and every CloudKit pull re-arm each running timer, and
        // cancel + re-create made AlarmKit's card flicker and churned the registries
        // for nothing — the sequence path has kept matching alarms since 1.0.4.
        if !payload.isPaused, payload.remaining > 0, ownsAlert(for: payload), keepsRunningAlarm(for: payload) {
            TimerStore.setAlarmKitArmed(id: payload.id, true)
            return
        }
        // Ringing for this very finish: a re-arm that leaves the finish where it was (a
        // rename or tone change pulled from another phone, a re-arm on launch) cancelled
        // the alert the person was hearing (audit 2026-12-17, A10). A moved finish (Stop
        // elsewhere, Repeat, Extend) still ends it below.
        if keepsRingingFinish(for: payload) {
            TimerStore.setAlarmKitArmed(id: payload.id, true)
            return
        }
        // Repeat tapped on the alert restarted the alarm's countdown; the stored copy
        // still has the finish it rang for until the app folds the Repeat in
        // (`reconcileRepeat`). A pull re-arming that copy (a rename from another phone)
        // cancelled the new run (alarms audit #8).
        if keepsPanelRepeat(for: payload) {
            TimerStore.setAlarmKitArmed(id: payload.id, true)
            return
        }
        await cancelAlarm(id: payload.id)
        // Pessimistic until AlarmKit actually accepts the alarm below — every early
        // return leaves no AlarmKit alarm armed, so extensions must arm their own.
        TimerStore.setAlarmKitArmed(id: payload.id, false)

        guard !payload.isPaused, payload.remaining > 0 else { return }

        guard ownsAlert(for: payload) else {
            // Both toggles off: a quiet notification, never AlarmKit.
            await NotificationScheduler.scheduleAlertAwaiting(for: payload)
            return
        }
        if await scheduleAlarm(for: payload, id: alarmID(for: payload.id)) == .scheduled {
            TimerStore.setAlarmKitArmed(id: payload.id, true)
        } else {
            // AlarmKit unavailable / denied / at capacity. A local notification is
            // a weaker alarm (one-shot, obeys the silent switch) but beats
            // finishing a timer in silence — same philosophy as
            // NotificationScheduler's own denial fallback.
            await NotificationScheduler.scheduleAlertAwaiting(for: payload)
        }
    }

    // `Frequency.armedAhead` occurrences survive the app being closed (two for yearly,
    // eight for daily/weekly/monthly). The app refills this window; these alarms use
    // fixed dates with no long countdown.
    static func annualAlarmID(timerID: String, year: Int, slot: Int = 0) -> UUID {
        derivedUUID("\(timerID)#annual.\(year).\(slot)")
    }
    /// Slots an occurrence in `year` may use: two for yearly (an extension over New
    /// Year's Eve puts two in one year), one per armed occurrence otherwise, plus one
    /// for the occurrence still ringing, which keeps its slot: with eight, a ringing daily
    /// alarm left the eighth date unarmed (audit 2026-12-19, AL5).
    static let annualSlotsPerYear = 9
    static func annualSlotIDs(timerID: String, year: Int, frequency: AnnualRecurrence.Frequency) -> [UUID] {
        (0..<(frequency == .yearly ? 2 : annualSlotsPerYear)).map { annualAlarmID(timerID: timerID, year: year, slot: $0) }
    }
    /// ~20k SHA-256 derivations per timer — computed once per process, then cached.
    /// Slots past the yearly two are only ever armed for the next eight occurrences of a
    /// shorter repeat, so a few years around now cover them.
    private static func annualIDs(timerID: String) -> Set<UUID> {
        if let cached = annualIDCache.withLock({ $0[timerID] }) { return cached }
        var ids = Set((1...9998).flatMap { year in (0...1).map { annualAlarmID(timerID: timerID, year: year, slot: $0) } })
        let year = Calendar(identifier: .gregorian).component(.year, from: Date())
        ids.formUnion(((year - 2)...(year + 3)).flatMap { y in (2..<annualSlotsPerYear).map { annualAlarmID(timerID: timerID, year: y, slot: $0) } })
        annualIDCache.withLock { $0[timerID] = ids }
        return ids
    }
    private static let annualIDCache = OSAllocatedUnfairLock<[String: Set<UUID>]>(initialState: [:])

    /// What planning needs to know about an existing annual-slot alarm: the fixed date it
    /// can be kept for (nil when it can't be kept: no fixed date, a countdown, a stale
    /// presentation), and whether it is ringing.
    /// `isAlerting`: the slot can't take another date — alerting, or just fired (below).
    struct AnnualSlot { var keptDate: Date?; var isAlerting: Bool }

    /// A slot whose alarm is alerting, or (unless the timer is paused) fired within the
    /// last 10 s and not marked alerting by AlarmKit yet: giving it the next date
    /// cancelled the alert at its zero crossing (cross-check X2, the repeat side of AL3).
    static func annualSlotBusy(alerting: Bool, scheduled: Date?, paused: Bool, now: Date = Date()) -> Bool {
        alerting || (!paused && justFired(intendedEnd: scheduled, now: now))
    }

    /// Which slot each upcoming date goes in. Dates already armed keep their slot first;
    /// only then do the rest take a free one. Deciding date by date gave a moved date the
    /// slot still holding the *next* date's alarm — then both dates claimed it, the next
    /// one counted as covered from the stale snapshot, and an extended daily repeat lost
    /// tomorrow's alarm and its notification. Pure, so it's unit-tested without AlarmKit.
    static func planAnnualSlots(dates: [Date], existing: [UUID: AnnualSlot], slots: (Date) -> [UUID]) -> [(Date, UUID)] {
        var planned: [(Date, UUID)] = []
        var unmatched: [Date] = []
        func taken(_ id: UUID) -> Bool { planned.contains(where: { $0.1 == id }) }
        for end in dates {
            let kept = slots(end).first { id in
                guard !taken(id), let date = existing[id]?.keptDate else { return false }
                return abs(date.timeIntervalSince(end)) < 1
            }
            if let kept { planned.append((end, kept)) } else { unmatched.append(end) }
        }
        for end in unmatched {
            if let free = slots(end).first(where: { !taken($0) && existing[$0]?.isAlerting != true }) {
                planned.append((end, free))
            }
        }
        return planned
    }
    /// An alarm whose end passed within the last 10 s: AlarmKit may not list it as
    /// alerting yet. Re-arms leave it, as they leave an alerting one (AL3).
    static func justFired(intendedEnd: Date?, now: Date = Date()) -> Bool {
        guard let intendedEnd else { return false }
        let since = now.timeIntervalSince(intendedEnd)
        return since >= 0 && since < 10
    }

    private static func performAnnualReschedule(for payload: TimerPayload) async {
        // This clock's reading (a floating celebration's yearly rule moves into this
        // zone), as the notification fallback reads it: unprojected, the alarms and the
        // excluded dates disagreed after a zone change and both rang.
        let current = payload.advancedSequence()
        guard let recurrence = current.recurrence else { return }
        // Both toggles off plans no AlarmKit slot, so the sweep below cancels any armed
        // before the edit — otherwise it kept ringing next to the quiet notification.
        let dates = ownsAlert(for: current) ? current.upcomingAnnualDates(limit: recurrence.frequency.armedAhead) : []
        let existing = Dictionary(((try? AlarmManager.shared.alarms) ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let slots = existing.mapValues { alarm -> AnnualSlot in
            var fixed: Date?
            var scheduled: Date?
            if case .fixed(let date)? = alarm.schedule {
                scheduled = date
                if alarm.countdownDuration == nil, signatureMatches(current, for: alarm.id) { fixed = date }
            }
            return AnnualSlot(keptDate: fixed, isAlerting: annualSlotBusy(alerting: alarm.state == .alerting, scheduled: scheduled, paused: current.isPaused))
        }
        let planned = planAnnualSlots(dates: dates, existing: slots) { end in
            annualSlotIDs(timerID: current.id, year: recurrence.year(of: end), frequency: recurrence.frequency)
        }
        let wanted = Set(planned.map { $0.1 })
        // Checked against the cached set, never copied: inserting into it copied ~20k
        // ids on every re-arm (alerts F13).
        let annual = annualIDs(timerID: current.id)
        let plain = alarmID(for: current.id)
        for id in existing.keys where (id == plain || annual.contains(id)) && !wanted.contains(id) {
            // A natural rollover leaves the just-fired alert for the person to dismiss —
            // also one AlarmKit hasn't marked alerting yet at the zero crossing (AL3).
            if !current.isPaused, let alarm = existing[id] {
                if alarm.state == .alerting { continue }
                if case .fixed(let fixed)? = alarm.schedule, justFired(intendedEnd: fixed) { continue }
            }
            try? AlarmManager.shared.cancel(id: id)
        }
        var covered: Set<Date> = []
        for (end, id) in planned {
            if let alarm = existing[id], case .fixed(let fixed)? = alarm.schedule,
               abs(fixed.timeIntervalSince(end)) < 1, alarm.countdownDuration == nil, signatureMatches(current, for: id) {
                covered.insert(end)
                continue
            }
            if existing[id] != nil { try? AlarmManager.shared.cancel(id: id) }
            var occurrence = current
            occurrence.endDate = end
            if await scheduleAlarm(for: occurrence, id: id, fixedAt: end) == .scheduled { covered.insert(end) }
        }
        TimerStore.setAlarmKitArmed(id: current.id, !covered.isEmpty)
        await NotificationScheduler.scheduleAlertAwaiting(for: current, excludingAnnualDates: covered)
    }

    // MARK: - The TV sounds the finish (option B, owner's picks 1A/2A, 2026-12-12)

    /// While a timer shows on a TV through Timer's video stream, its end plays on the
    /// TV ("Time's up" with the tone, `TVStream.soundsFinish`). An AlarmKit alarm at the
    /// end would take the TV away (its sound moves the route to this phone's speaker and
    /// the TV drops to its AirPlay screen; Sony, 2026-12-12), so a few seconds before the
    /// end the live app hands off (`holdForTV`): an alert-only backup alarm at
    /// end + `tvFinishWindow` is armed first, then the on-time alarm is cancelled, and a
    /// buzz-only notification at the end gives the Lock Screen Stop/Repeat (iOS refused
    /// to start a Lock Screen card from the background: "visibility"). Nobody stops it →
    /// the backup rings full screen at +60 s (2A). Until the hand-off the on-time alarm
    /// stays armed, so a closed app or a TV that's off rings on time as before.
    static let tvFinishWindow: TimeInterval = 60

    static func tvBackupID(for timerID: String) -> UUID { derivedUUID("\(timerID)#tv") }

    /// Timers handed off to the TV in this process, by the end they were handed off for.
    /// Process-local on purpose: a relaunch has no stream, so nothing is held.
    private static let tvHeld = OSAllocatedUnfairLock<[String: Date]>(initialState: [:])

    static func isHeldForTV(id: String) -> Bool { tvHeld.withLock { $0[id] != nil } }

    /// The timer a TV shows now through TVStream, nil when none.
    private static let tvShowing = OSAllocatedUnfairLock<String?>(initialState: nil)
    static func setShownOnTV(_ id: String?) { tvShowing.withLock { $0 = id } }

    /// TVStream, a few seconds before the end while the TV is fetching the stream.
    /// False when the backup couldn't be armed (AlarmKit denied or refused): the
    /// on-time alarm then stays, and the phone rings at the end as usual.
    static func holdForTV(_ payload: TimerPayload) async -> Bool {
        tvHeld.withLock { $0[payload.id] = payload.endDate }
        await rescheduleAwaiting(for: payload)
        return isHeldForTV(id: payload.id)
    }

    /// TVStream stopped showing this timer. If it has already ended (decided here, on
    /// the timer's queue, not by the caller: a TV lost a moment before the end would
    /// otherwise find nothing left to arm) the backup moves to now, so the phone rings.
    /// Otherwise it re-arms as usual and the timer gets its on-time alarm back.
    static func releaseTV(_ payload: TimerPayload) async {
        let held = tvHeld.withLock { $0.removeValue(forKey: payload.id) } != nil
        await Serializer.shared.runAndWait(payload.id) {
            // A second of margin: an on-time alarm for under a second may never be armed.
            guard held, payload.endDate <= Date().addingTimeInterval(1), tvFinishWindowOpen(payload, at: Date()) else {
                NotificationScheduler.cancel(id: payload.id)
                await performReschedule(for: payload)
                return
            }
            let backup = tvBackupID(for: payload.id)
            try? AlarmManager.shared.cancel(id: backup)
            // The buzz goes only once a backup is armed: cancelled first, a failure of
            // both left the finish with nothing at all (audit 2026-12-19, AL10).
            if await scheduleAlarm(for: payload, id: backup, fixedAt: Date().addingTimeInterval(2), tvBackup: true) == .scheduled {
                NotificationScheduler.cancel(id: payload.id)
                // Recorded as the window's backup, so a re-arm before it rings keeps it.
                recordScheduled(signature: signature(of: payload) + "|tv", end: payload.endDate.addingTimeInterval(tvFinishWindow), for: backup)
                TimerStore.setAlarmKitArmed(id: payload.id, true)
            } else if await scheduleAlarm(for: payload, id: backup, fixedAt: payload.endDate.addingTimeInterval(tvFinishWindow), tvBackup: true) == .scheduled {
                NotificationScheduler.cancel(id: payload.id)
            } else {
                // Neither took: the app is running (the stream just ended), so it rings
                // itself, and the buzz stays.
                print("AlarmController: TV backup could not be re-armed for \(payload.id)")
                await MainActor.run { InAppRinging.shared.start(payload, sound: true, vibrate: false) }
            }
        }
    }

    /// Whether the backup alarm is still set (or ringing) for this timer.
    static func tvBackupPending(id: String) -> Bool {
        ((try? AlarmManager.shared.alarms) ?? []).contains { $0.id == tvBackupID(for: id) }
    }

    /// Stops that don't re-arm (Done, the list's banner, Show on Screen's Stop, and
    /// Messages or the Clip, which can't reach AlarmKit at all): drop the TV backup, or it
    /// still rang at +60 s. Run from the list's one-second tick; reads AlarmKit only
    /// when a stopped finish is within its minute (plus a margin).
    static func dropStoppedTVBackups(_ payloads: [TimerPayload], at date: Date) {
        let stopped = payloads.filter {
            $0.sequence == nil && $0.recurrence == nil && !$0.isPaused && $0.endDate <= date
                && date < $0.endDate.addingTimeInterval(tvFinishWindow + 10) && TimerStore.isFinishAcknowledged(id: $0.id)
        }
        guard !stopped.isEmpty, let alarms = try? AlarmManager.shared.alarms else { return }
        let listed = Set(alarms.filter { $0.state != .alerting }.map(\.id))
        for payload in stopped where listed.contains(tvBackupID(for: payload.id)) {
            reschedule(for: payload)
        }
    }

    /// The finish is still the TV's to sound: alarm on, not stopped, within the minute.
    static func tvFinishWindowOpen(_ payload: TimerPayload, at date: Date) -> Bool {
        payload.sequence == nil && payload.recurrence == nil && payload.alarmEnabled && !payload.isPaused
            && !TimerStore.isFinishAcknowledged(id: payload.id) && date < payload.endDate.addingTimeInterval(tvFinishWindow)
    }

    /// Part of `performReschedule` (plain timers): true when it armed or kept the TV
    /// hand-off and nothing else should be scheduled. Otherwise drops a backup that no
    /// longer applies (Stop, Repeat, extend, pause, delete) and returns false. A backup
    /// that still applies is kept even without a hold in this process (a relaunch, a
    /// pull or the foreground re-arm during the minute), since it's the 2A ring.
    private static func armTVFinish(_ payload: TimerPayload) async -> Bool {
        let backup = tvBackupID(for: payload.id)
        let fireAt = payload.endDate.addingTimeInterval(tvFinishWindow)
        let existing = ((try? AlarmManager.shared.alarms) ?? []).first { $0.id == backup }
        let backupMatches = existing.map { alarm in
            alarm.state == .alerting || (intendedEnd(for: backup).map { abs($0.timeIntervalSince(fireAt)) < 1 } ?? false)
        } ?? false
        let open = tvFinishWindowOpen(payload, at: Date()) && AlarmManager.shared.authorizationState == .authorized
        let heldEnd = tvHeld.withLock { $0[payload.id] }
        let held = open && heldEnd.map { abs($0.timeIntervalSince(payload.endDate)) < 1 } == true

        if held || (open && backupMatches && payload.remaining <= 0) {
            if !backupMatches {
                if existing != nil { try? AlarmManager.shared.cancel(id: backup) }
                // Backup first: if it can't be armed, keep the on-time alarm.
                guard await scheduleAlarm(for: payload, id: backup, fixedAt: fireAt, tvBackup: true) == .scheduled else {
                    tvHeld.withLock { $0[payload.id] = nil }
                    return false
                }
            }
            await cancelAlarm(id: payload.id)
            TimerStore.setAlarmKitArmed(id: payload.id, true)
            if payload.remaining > 0 {
                // Stop and Repeat on the Lock Screen at the end: the buzz-only
                // notification's actions (AppDelegate), with a silent tone so the TV keeps
                // the sound. Its sound didn't take the TV (quiet timer, Sony, 2026-12-12).
                var buzz = payload
                buzz.alarmEnabled = false
                buzz.vibrationEnabled = true
                await NotificationScheduler.scheduleAlertAwaiting(for: buzz)
            }
            return true
        }
        // Dropped only for a real change (Stop, Repeat, extend, pause, alarm off): never
        // because the window just closed, when it's about to ring or ringing (2A).
        let stillTheFinish = backupMatches && payload.remaining <= 0 && !payload.isPaused && payload.alarmEnabled
            && !TimerStore.isFinishAcknowledged(id: payload.id)
        if existing != nil, !stillTheFinish {
            try? AlarmManager.shared.cancel(id: backup)
        }
        if heldEnd != nil, !held { tvHeld.withLock { $0[payload.id] = nil } }
        return stillTheFinish
    }

    /// The stream ended itself at the end of the minute: the backup rings next, as is.
    static func dropTVHold(id: String) { tvHeld.withLock { $0[id] = nil } }

    // MARK: - Sequence pre-armed window

    /// How many phase occurrences (current + following) get their own AlarmKit alarm
    /// ahead of time. Bounded because AlarmKit has an undocumented per-app cap
    /// (`maximumLimitReached`) shared with every other timer; the window refills
    /// whenever the app reschedules this sequence (open/foreground/Next/any mutation).
    static let sequenceWindow = 8

    /// A sequence arms one AlarmKit alarm per upcoming phase occurrence, each with its
    /// own id (`phaseAlarmID`), instead of one alarm re-armed by the app at every
    /// boundary. Before this, tapping the primary Stop on a phase alert (rather than
    /// "Next") left nothing armed for the following phase until the app next ran — a
    /// locked phone never rang again for the rest of the sequence.
    ///
    /// - An earlier occurrence's alarm is never cancelled while it's *alerting*, so the
    ///   alert for the phase that just finished (index current-1 once advanced) is never
    ///   touched — that's what lets onAppear/scenePhase re-arm right after the app was
    ///   opened from a ringing phase alert without killing it. Earlier occurrences still
    ///   counting down/scheduled/paused are stale (e.g. skipped by "Next") and cancelled.
    /// - An existing alarm whose `.fixed` date and preAlert already match is kept, not
    ///   cancelled and re-created, so re-arming an unchanged sequence is a no-op for
    ///   AlarmKit (no Live Activity flicker). Matching uses a 1s tolerance — AlarmKit
    ///   isn't guaranteed to round-trip `Date` exactly.
    /// - The current phase keeps the exact config plain timers use (`preAlert:
    ///   remaining`, no schedule) unless pending; only *future* occurrences, whose
    ///   countdown window hasn't started yet, get `.fixed(end)` + `preAlert: duration`
    ///   — the one `.fixed` combination confirmed on device (see `scheduleAlarm`).
    private static func performSequenceReschedule(for handed: TimerPayload) async {
        // Brought up to date first, as the yearly path is: a phase that ended while this
        // job waited its turn (the push handler arms one timer after another) left an
        // empty window, and every alarm from it on, a ringing one too, was cancelled
        // (alarms audit #3). Idempotent for a copy already current.
        let payload = handed.advancedSequence()
        // The run-out warning (A6) is re-planned below; gone with the run otherwise.
        let warningID = NotificationScheduler.runOutWarningID(id: payload.id)
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [warningID])
        guard let sequence = payload.sequence, let current = payload.sequenceGlobalIndex else { return }
        let total = sequence.phases.count * sequence.loopCount
        let existing = Dictionary(((try? AlarmManager.shared.alarms) ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        let window = (payload.isPaused || payload.remaining <= 0) ? [] : payload.upcomingSequencePhases(limit: sequenceWindow)
        let now = Date()
        let currentID = phaseAlarmID(timerID: payload.id, globalIndex: current)
        var kept: Set<UUID> = []
        // Paused: keep the current phase's alarm alive in AlarmKit's paused state (its
        // Live Activity shows Resume); every later pre-armed phase is cancelled below,
        // since their fixed dates no longer hold — resuming re-arms the whole window.
        if payload.isPaused, payload.remaining > 0, ownsAlert(for: payload), await armPaused(payload, id: currentID) {
            kept.insert(currentID)
        }
        var toSchedule: [(occurrence: ScheduledPhase, projected: TimerPayload, id: UUID, fixedAt: Date?)] = []
        for (offset, occurrence) in window.enumerated() {
            let id = phaseAlarmID(timerID: payload.id, globalIndex: occurrence.globalIndex)
            let projected: TimerPayload
            let fixedAt: Date?
            if offset == 0 {
                projected = payload
                fixedAt = payload.isPending() ? payload.endDate : nil
            } else {
                // Countdown window must still lie in the future — never `.fixed` a
                // phase whose countdown would already be running (unverified behavior).
                guard occurrence.endDate.addingTimeInterval(-occurrence.phase.duration) > now else { continue }
                projected = payload.materializingPhase(globalIndex: occurrence.globalIndex, startingAt: occurrence.endDate.addingTimeInterval(-occurrence.phase.duration))
                fixedAt = occurrence.endDate
            }
            guard ownsAlert(for: projected) else { continue }
            // The signature check makes a tone change (Settings) or edit re-create the
            // kept alarm, as the plain and annual keep-paths already do.
            if let alarm = existing[id], signatureMatches(projected, for: id),
               matchesPrearmed(alarm, endDate: occurrence.endDate, duration: occurrence.phase.duration)
                || (offset == 0 && fixedAt == nil && matchesRunning(alarm, id: id, endDate: occurrence.endDate)) {
                kept.insert(id)
                continue
            }
            toSchedule.append((occurrence, projected, id, fixedAt))
        }

        // Cancel everything from the current occurrence onward that isn't being kept,
        // plus the single-id alarm 1.0.3 and earlier used for every sequence phase.
        var stale: [UUID] = [alarmID(for: payload.id)]
        if current < total {
            // Never one ringing or just fired that isn't being replaced here: a copy
            // handed in a loop behind (a one-phase sequence that just ran out reads as
            // unmoved) cancelled the final phase's alert as the app opened (alarms
            // audit #1).
            let replaced = Set(toSchedule.map(\.id))
            stale += (current..<total).map { phaseAlarmID(timerID: payload.id, globalIndex: $0) }
                .filter { id in
                    replaced.contains(id)
                        || !((existing[id].map { $0.state == .alerting } ?? false) || justFired(intendedEnd: intendedEnd(for: id)))
                }
        }
        // Earlier occurrences are over as far as the model is concerned — cancel any
        // still counting down / scheduled / paused (e.g. "Next" tapped on the Live
        // Activity mid-phase left the skipped phase's alarm running: two cards, and it
        // would still have rung). Only one actually *alerting* is left alone: that's
        // the just-finished phase's alert the user hasn't dismissed yet.
        // Nor one whose end has only just passed: at the zero crossing AlarmKit can still
        // list it counting down for a moment, and cancelling it then lost the alert (AL3).
        stale += (0..<min(current, total)).map { phaseAlarmID(timerID: payload.id, globalIndex: $0) }
            .filter { existing[$0].map { $0.state != .alerting } ?? false }
            .filter { !justFired(intendedEnd: intendedEnd(for: $0)) }
        #if DEBUG
        func occ(_ id: UUID) -> String {
            (0..<total).first { phaseAlarmID(timerID: payload.id, globalIndex: $0) == id }.map(String.init) ?? "?"
        }
        let states = (0..<total).compactMap { i -> String? in
            existing[phaseAlarmID(timerID: payload.id, globalIndex: i)].map { "\(i):\($0.state)" }
        }.joined(separator: ",")
        logAlertButton("seq-rearm timer=\(payload.id.prefix(8)) current=\(current) existing=[\(states)] kept=[\(kept.map(occ).sorted().joined(separator: ","))] cancel=[\(stale.filter { existing[$0] != nil && !kept.contains($0) }.map(occ).joined(separator: ","))] new=[\(toSchedule.map { String($0.occurrence.globalIndex) }.joined(separator: ","))]")
        #endif
        for id in stale where existing[id] != nil && !kept.contains(id) {
            try? AlarmManager.shared.cancel(id: id)
        }

        var currentArmed = kept.contains(currentID)
        var covered = Set(window.filter { kept.contains(phaseAlarmID(timerID: payload.id, globalIndex: $0.globalIndex)) }.map(\.globalIndex))
        for entry in toSchedule {
            let result = await scheduleAlarm(for: entry.projected, id: entry.id, fixedAt: entry.fixedAt)
            if result == .scheduled { covered.insert(entry.occurrence.globalIndex) }
            if entry.id == currentID {
                currentArmed = result == .scheduled

            }
            if result == .limitReached {
                print("AlarmController: AlarmKit alarm limit reached pre-arming \(payload.id) at phase occurrence \(entry.occurrence.globalIndex)")
            }
            #if DEBUG
            if result != .scheduled { logAlertButton("seq-rearm timer=\(payload.id.prefix(8)) occurrence=\(entry.occurrence.globalIndex) result=\(result)") }
            #endif
            if result != .scheduled && entry.id != currentID { break }
        }
        TimerStore.setAlarmKitArmed(id: payload.id, currentArmed || !covered.isEmpty)
        if !window.isEmpty {
            // Pre-arm notifications only for phases AlarmKit did not cover. This
            // includes quiet phases and scheduling failures, without double alerts.
            await NotificationScheduler.scheduleAlertAwaiting(for: payload, excludingSequenceIndices: covered)
            // Added after: that call cancels the timer's notifications first.
            await scheduleRunOutWarning(for: payload, window: window, covered: covered, id: warningID)
        }
    }

    /// When to warn that a sequence is about to go quiet (1.0.18 A6): at the end of
    /// the second-to-last occurrence AlarmKit holds, when only one armed alarm is left,
    /// and only when a ringing phase lies past them (the window couldn't hold the
    /// rest of the run). Background refresh tops the window up when iOS runs it; this
    /// covers the times it doesn't. Nil otherwise. Pure.
    static func runOutWarningDate(window: [ScheduledPhase], covered: Set<Int>,
                                  sequence: SequenceInfo, now: Date = Date()) -> Date? {
        let total = sequence.phases.count * sequence.loopCount
        guard let last = window.last, last.globalIndex < total - 1 else { return nil }
        let rings: (SequencePhase) -> Bool = { $0.alarmEnabled || $0.vibrationEnabled }
        // A ringing occurrence past the window, within one loop of it (phases repeat).
        let later = (last.globalIndex + 1..<min(total, last.globalIndex + 1 + sequence.phases.count))
        guard later.contains(where: { rings(sequence.phases[$0 % sequence.phases.count]) }) else { return nil }
        let armed = window.filter { covered.contains($0.globalIndex) }
        guard armed.count >= 2 else { return nil }
        let date = armed[armed.count - 2].endDate
        return date > now ? date : nil
    }

    private static func scheduleRunOutWarning(for payload: TimerPayload, window: [ScheduledPhase],
                                              covered: Set<Int>, id: String) async {
        guard let sequence = payload.sequence,
              let date = runOutWarningDate(window: window, covered: covered, sequence: sequence) else { return }
        let content = UNMutableNotificationContent()
        let name = sequence.phases.first?.label.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        content.title = name.isEmpty ? String(localized: "Your sequence will go quiet") : String(localized: "“\(name)” will go quiet")
        content.body = String(localized: "Its alarms are set for one more phase. Open Timer to keep it ringing.")
        content.sound = .default
        // Not "timerID": finish handling reads that key; this is no finish.
        content.userInfo = ["runOutTimerID": payload.id]
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, date.timeIntervalSinceNow), repeats: false)
        let request = UNNotificationRequest(identifier: id, content: content, trigger: trigger)
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            NotificationScheduler.addReminders([request], timerID: id, add: { picked, added in
                let group = DispatchGroup()
                for request in picked {
                    group.enter()
                    UNUserNotificationCenter.current().add(request) { _ in group.leave() }
                }
                group.notify(queue: .global(), execute: added)
            }, completion: { done.resume() })
        }
    }

    /// Paused payload: keep an AlarmKit alarm alive in its paused state rather than
    /// cancelling it, so its Live Activity stays on the Lock Screen / Dynamic Island
    /// showing Resume (TimerAlarmActivityWidget) — like the Clock app's timer. True
    /// when an alarm for `id` is now paused at the payload's `pausedRemaining`.
    /// - Running alarm → `AlarmManager.pause(id:)` in place.
    /// - Already paused at the same remaining time → left alone.
    /// - Paused at a *different* time (extended while paused), or no alarm at all →
    ///   AlarmKit can't edit a paused alarm's duration, so a fresh alarm counting down
    ///   the new remaining time is scheduled and paused straight away. Before this the
    ///   paused card kept showing the pre-extend time until resume.
    /// The remaining time each alarm was paused at is recorded per alarm id, since
    /// `Alarm` doesn't expose its elapsed time. Resuming goes through the normal path:
    /// a paused alarm doesn't match a fresh config, so it's cancelled and re-created.
    private static func armPaused(_ payload: TimerPayload, id: UUID) async -> Bool {
        guard let remaining = payload.pausedRemaining, remaining > 0 else { return false }
        let existing = (try? AlarmManager.shared.alarms)?.first(where: { $0.id == id })
        switch existing?.state {
        case .paused?:
            if let recorded = pausedRemaining(for: id), abs(recorded - remaining) < 1, signatureMatches(payload, for: id) { return true }
            try? AlarmManager.shared.cancel(id: id)
        case .countdown?:
            // Pausing in place freezes whatever the alarm has left now; a pause arriving
            // late (CloudKit, a busy queue) would freeze less than `remaining` and the
            // paused card would show the wrong time. Re-create it then instead.
            let alarmLeft = intendedEnd(for: id).map { $0.timeIntervalSinceNow } ?? remaining
            if abs(alarmLeft - remaining) < 1, signatureMatches(payload, for: id), (try? AlarmManager.shared.pause(id: id)) != nil {
                recordPausedRemaining(remaining, for: id)
                return true
            }
            try? AlarmManager.shared.cancel(id: id)
        case .some:
            try? AlarmManager.shared.cancel(id: id)
        case nil:
            break
        }
        guard await scheduleAlarm(for: payload, id: id) == .scheduled else { return false }
        guard (try? AlarmManager.shared.pause(id: id)) != nil else {
            try? AlarmManager.shared.cancel(id: id)
            return false
        }
        recordPausedRemaining(remaining, for: id)
        return true
    }

    // MARK: - Per-alarm records (App Group maps keyed by alarm id)

    private static var appGroup: UserDefaults? { UserDefaults(suiteName: "group.com.lokesh.sharedTimer") }

    /// A whole per-alarm map, empty when nothing is recorded yet.
    private static func records<Value>(_ key: String, in defaults: UserDefaults) -> [String: Value] {
        defaults.dictionary(forKey: key) as? [String: Value] ?? [:]
    }

    /// One alarm's entry in a per-alarm map.
    private static func record<Value>(_ key: String, for id: UUID) -> Value? {
        (appGroup?.dictionary(forKey: key) as? [String: Value])?[id.uuidString]
    }

    /// The alarms AlarmKit holds now; the record helpers drop entries for any other id.
    /// Read once per record call, never once per map.
    private static func liveAlarmIDs() -> Set<String> {
        Set(((try? AlarmManager.shared.alarms) ?? []).map(\.id.uuidString))
    }

    private static let pausedRemainingKey = "alarmPausedRemaining"

    private static func pausedRemaining(for id: UUID) -> TimeInterval? {
        record(pausedRemainingKey, for: id)
    }

    /// Also prunes entries for alarms AlarmKit no longer holds, so this stays tiny.
    private static func recordPausedRemaining(_ remaining: TimeInterval, for id: UUID) {
        guard let defaults = appGroup else { return }
        let live = liveAlarmIDs()
        var map: [String: Double] = records(pausedRemainingKey, in: defaults).filter { live.contains($0.key) }
        map[id.uuidString] = remaining
        defaults.set(map, forKey: pausedRemainingKey)
    }

    private static let signatureKey = "alarmPresentationSignature"

    /// What an alarm shows/plays that can change without its time changing — the
    /// title and the tone (alarm.caf vs vibration_silent.caf). The keep-existing paths
    /// (`armPaused`, annual fixed alarms) only compare times, so without this an edit
    /// (rename, Alarm toggle), local or arriving through CloudKit, would leave the old
    /// title/tone armed.
    private static func signature(of payload: TimerPayload) -> String {
        // The tone joins the signature so changing it in Settings re-creates armed alarms.
        "\(payload.label)|\(payload.alarmEnabled ? AlarmTone.selected.rawValue : "silent")"
            // A view-only alert has a different second button; a permission change must
            // re-create kept alarms.
            + (TimerStore.isReadOnly(id: payload.id) ? "|viewonly" : "")
            // A celebration's card shows sparkles: re-create kept alarms armed without it.
            + (payload.celebration != nil ? "|party" : "")
    }

    /// No recorded signature (an alarm scheduled before this existed) counts as a
    /// mismatch: the alarm is re-created once, never left stale.
    private static func signatureMatches(_ payload: TimerPayload, for id: UUID) -> Bool {
        let recorded: String? = record(signatureKey, for: id)
        return recorded == signature(of: payload)
    }

    /// Records a just-scheduled alarm's presentation signature and intended fire date,
    /// pruning entries for alarms AlarmKit no longer holds (like `recordPausedRemaining`)
    /// — one `AlarmManager.alarms` read for both maps, instead of one per map per
    /// scheduled alarm (an 8-phase sequence window schedules up to 9).
    private static func recordScheduled(signature: String, end: Date, for id: UUID) {
        guard let defaults = appGroup else { return }
        let live = liveAlarmIDs()
        var signatures: [String: String] = records(signatureKey, in: defaults).filter { live.contains($0.key) }
        signatures[id.uuidString] = signature
        defaults.set(signatures, forKey: signatureKey)
        // A fired alarm someone stopped is no longer listed, but `dismissedFinishes` needs
        // its fire time to end the overtime count: keep it for the count's hour, or any
        // alarm scheduled in between (Siri, a pull, another timer) erased it first.
        let overtimeCutoff = Date().addingTimeInterval(-TimerPayload.overtimeLimit).timeIntervalSince1970
        var ends: [String: Double] = records(intendedEndKey, in: defaults)
            .filter { live.contains($0.key) || ($0.value >= overtimeCutoff && $0.value <= Date().timeIntervalSince1970) }
        ends[id.uuidString] = end.timeIntervalSince1970
        defaults.set(ends, forKey: intendedEndKey)
    }

    private static let intendedEndKey = "alarmIntendedEnd"

    /// When each alarm was scheduled to fire. `Alarm` exposes neither elapsed nor
    /// remaining time for a plain countdown, so this is the only way to tell whether a
    /// running alarm still matches the payload (keep it, don't re-create) and how much
    /// time it really has left when it's paused late.
    // MARK: - Overtime after a dismissed alarm (owner's call, 2026-11-27)

    /// A finished timer counts "+10:00" until Stop acknowledges it. With AlarmKit the
    /// Stop is the system's button, which the app is never told about, so the count used
    /// to run on for the full hour. An alarm that was armed here, whose fire time has
    /// passed and which is no longer in AlarmKit's list was dismissed — a ringing one is
    /// still listed (`.alerting`), and a Repeat from the alert lists it again counting
    /// down. Never-armed / re-armed timers (the flag is cleared on every reschedule) keep
    /// the old behaviour.
    static func wasDismissed(armed: Bool, intendedEnd: Date?, alarmListed: Bool, at date: Date) -> Bool {
        guard armed, !alarmListed, let intendedEnd else { return false }
        return intendedEnd <= date
    }

    /// Ids of finished plain timers/countdowns still counting overtime whose full-screen
    /// alarm was dismissed. Reads AlarmKit only when there is such a timer.
    static func dismissedFinishes(_ payloads: [TimerPayload], at date: Date = Date()) -> [String] {
        let candidates = payloads.filter {
            $0.overtime(at: date) != nil && !TimerStore.isFinishAcknowledged(id: $0.id) && TimerStore.isAlarmKitArmed(id: $0.id)
        }
        guard !candidates.isEmpty, AlarmManager.shared.authorizationState == .authorized,
              let alarms = try? AlarmManager.shared.alarms else { return [] }
        let listed = Set(alarms.map(\.id))
        return candidates.filter { payload in
            // The TV sounds this finish and its backup is still waiting: the on-time
            // alarm was handed off, not dismissed (acknowledging would silence the TV).
            if listed.contains(tvBackupID(for: payload.id)) { return false }
            let id = alarmID(for: payload.id)
            return wasDismissed(armed: true, intendedEnd: intendedEnd(for: id), alarmListed: listed.contains(id), at: date)
        }.map(\.id)
    }

    private static func intendedEnd(for id: UUID) -> Date? {
        (record(intendedEndKey, for: id) as Double?).map(Date.init(timeIntervalSince1970:))
    }


    /// A plain timer's alarm that is still counting down to `payload.endDate` (within
    /// 1s, via the recorded intended end) with a matching presentation signature.
    private static func keepsRunningAlarm(for payload: TimerPayload) -> Bool {
        let id = alarmID(for: payload.id)
        guard let alarm = ((try? AlarmManager.shared.alarms) ?? []).first(where: { $0.id == id }) else { return false }
        return signatureMatches(payload, for: id) && matchesRunning(alarm, id: id, endDate: payload.endDate)
    }

    /// True when `alarm` is the current phase's plain countdown and still fires at
    /// `endDate`. Without this the running phase never matched `matchesPrearmed` (it has
    /// no `.fixed` schedule) and was cancelled and re-created on every foreground.
    private static func keepsRingingFinish(for payload: TimerPayload) -> Bool {
        let id = alarmID(for: payload.id)
        guard let alarm = ((try? AlarmManager.shared.alarms) ?? []).first(where: { $0.id == id }) else { return false }
        let end = intendedEnd(for: id)
        return keepsRingingFinish(payload, alerting: treatsAsRinging(alerting: alarm.state == .alerting, intendedEnd: end),
                                  intendedEnd: end, acknowledged: TimerStore.isFinishAcknowledged(id: payload.id))
    }

    private static func keepsPanelRepeat(for payload: TimerPayload) -> Bool {
        let id = alarmID(for: payload.id)
        guard let alarm = ((try? AlarmManager.shared.alarms) ?? []).first(where: { $0.id == id }) else { return false }
        return keepsPanelRepeat(payload, counting: alarm.state == .countdown, intendedEnd: intendedEnd(for: id),
                                acknowledged: TimerStore.isFinishAcknowledged(id: payload.id))
    }

    /// A plain finished copy whose alarm counts down again although its recorded end
    /// (the finish this copy still has) has passed: Repeat on the alert. Pure.
    static func keepsPanelRepeat(_ payload: TimerPayload, counting: Bool, intendedEnd: Date?, acknowledged: Bool, at date: Date = Date()) -> Bool {
        guard counting, !acknowledged, let intendedEnd, intendedEnd <= date, payload.sequence == nil, payload.recurrence == nil,
              !payload.isPaused, payload.endDate <= date, ownsAlert(for: payload) else { return false }
        return abs(intendedEnd.timeIntervalSince(payload.endDate)) < 1
    }

    /// Ringing, or about to: at the zero crossing AlarmKit can list the alarm as still
    /// counting down for a moment, and a re-arm then (a rename pulled as it ended)
    /// cancelled it and nothing rang (alarms audit #4; the sequence and yearly paths
    /// had this guard already). Pure.
    static func treatsAsRinging(alerting: Bool, intendedEnd: Date?, now: Date = Date()) -> Bool {
        alerting || justFired(intendedEnd: intendedEnd, now: now)
    }

    /// A plain timer whose own alarm is ringing for the end it still has: finished,
    /// not paused, not stopped on this phone (a Stop acknowledges, then re-arms to
    /// silence it), alarm or vibrate still on (an edit turning both off ends it, as
    /// before), and the alarm's recorded end within a second of it. A Stop of a ringing
    /// timer is never pushed (it is this phone's own), so a pulled copy with the same
    /// end is an edit.
    static func keepsRingingFinish(_ payload: TimerPayload, alerting: Bool, intendedEnd: Date?, acknowledged: Bool = false, at date: Date = Date()) -> Bool {
        guard alerting, !acknowledged, let intendedEnd, payload.sequence == nil, payload.recurrence == nil, ownsAlert(for: payload),
              !payload.isPaused, payload.endDate <= date else { return false }
        return abs(intendedEnd.timeIntervalSince(payload.endDate)) < 1
    }

    private static func matchesRunning(_ alarm: Alarm, id: UUID, endDate: Date) -> Bool {
        guard alarm.state == .countdown, let end = intendedEnd(for: id) else { return false }
        return abs(end.timeIntervalSince(endDate)) < 1
    }

    /// The `.fixed` date for an alarm with a `countdown`-long countdown that must ring at
    /// `fireAt`. AlarmKit changed its meaning: on iOS 26 it was confirmed on device to be
    /// the fire date; on iOS 27 (iPhone 14 Pro, 27.2, 2026-11-29) it is when the countdown
    /// *starts* — a pre-armed phase set to its end rang one whole phase late (probe:
    /// fixed = end, preAlert 8 s, rang end + 8.1 s), so a phase seemed silent and every
    /// later alert belonged to the phase before. Alert-only alarms (annual, no
    /// countdown) still fire at their date. Re-verify on each new iOS (device test
    /// `prearmedPhaseRingsAtItsEnd`).
    static func countdownScheduleDate(fireAt: Date, countdown: TimeInterval) -> Date {
        if #available(iOS 27, *) { return fireAt.addingTimeInterval(-countdown) }
        return fireAt
    }

    /// True when `alarm` is already the pre-armed `.fixed` alarm for this occurrence.
    /// Never a paused one: this only runs for a running sequence, and a phase paused in
    /// place then resumed within 1 s kept its paused alarm — the phase never rang.
    private static func matchesPrearmed(_ alarm: Alarm, endDate: Date, duration: TimeInterval) -> Bool {
        guard alarm.state != .paused, case .fixed(let date)? = alarm.schedule,
              abs(date.timeIntervalSince(countdownScheduleDate(fireAt: endDate, countdown: duration))) < 1,
              let preAlert = alarm.countdownDuration?.preAlert,
              abs(preAlert - duration) < 1 else { return false }
        return true
    }

    /// Remote deletions carry only an id; an extension may already have removed the
    /// stored payload. Shared sequence occurrence counts are bounded by the wire
    /// format, so derived phase ids can still be cancelled without that payload.
    /// Prefer clear(_:) when the full local sequence is available.
    static func clear(id: String) {
        NotificationScheduler.cancel(id: id)
        TimerStore.setAlarmKitArmed(id: id, false)
        enqueue(id) {
            NotificationScheduler.cancel(id: id)
            // Again inside the queue: a reschedule queued earlier sets it back to true.
            TimerStore.setAlarmKitArmed(id: id, false)
            await cancelEveryDerivedAlarm(id: id)
        }
    }

    /// Awaitable `clear(id:)`, for a caller the system may suspend as soon as it
    /// returns (the background push handler) — see `rescheduleAwaiting`.
    static func clearAwaiting(id: String) async {
        NotificationScheduler.cancel(id: id)
        TimerStore.setAlarmKitArmed(id: id, false)
        await Serializer.shared.runAndWait(id) {
            NotificationScheduler.cancel(id: id)
            TimerStore.setAlarmKitArmed(id: id, false)
            await cancelEveryDerivedAlarm(id: id)
        }
    }

    private static func cancelEveryDerivedAlarm(id: String) async {
        let existing = ((try? AlarmManager.shared.alarms) ?? []).map(\.id)
        for alarmID in existing where isDerivedAlarm(alarmID, of: id) { try? AlarmManager.shared.cancel(id: alarmID) }
    }

    // MARK: - A person's tap on the ringing alert

    /// Ends a ringing alarm of this timer because a person tapped a button on its alert
    /// (Next, Next Year/…, Cancel, Open) — before any check of the stored copy. Without
    /// it the alert stayed on screen: AlarmKit doesn't dismiss after a `.custom` button,
    /// and the reschedule deliberately keeps an earlier occurrence that is ringing. In
    /// the reported case the app was in front, its clock had already stored the next
    /// phase, and Next returned at the "already past it" guard without touching AlarmKit.
    /// Only explicit actions call this: clock-driven paths (tick, foreground, background
    /// refresh, the stray sweep, pulls) must never end a ringing occurrence (the "alert
    /// flashes and disappears" bug). `ids` nil = every alarm id this timer can own.
    static func dismissRinging(timerID: String, ids: [UUID]? = nil, reason: String) async {
        await Serializer.shared.runAndWait(timerID) { endRingingNow(timerID: timerID, ids: ids, reason: reason) }
    }

    /// A person changed this timer in the app (pause, extend, resume, start now, edit,
    /// repeat — owner's call, 2026-11-27): an earlier occurrence still ringing is over.
    /// Queued on the timer's serializer, so it runs before the reschedule the same change
    /// enqueues next. Never from clock-driven paths.
    static func endRingingForChange(timerID: String) {
        enqueue(timerID) { endRingingNow(timerID: timerID, ids: nil, reason: "change") }
    }

    private static func endRingingNow(timerID: String, ids: [UUID]?, reason: String) {
        // Every change runs this: a membership check against cached sets, not ~26k ids
        // rebuilt each time (alerts F13).
        let listed = ids.map(Set.init)
        let isCandidate = { (alarmID: UUID) in listed?.contains(alarmID) ?? isDerivedAlarm(alarmID, of: timerID) }
        let ringing = ((try? AlarmManager.shared.alarms) ?? []).filter { isCandidate($0.id) && $0.state == .alerting }
        for alarm in ringing {
            do { try AlarmManager.shared.stop(id: alarm.id) } catch { try? AlarmManager.shared.cancel(id: alarm.id) }
        }
        #if DEBUG
        guard !ringing.isEmpty || reason != "change" else { return }
        let after = ((try? AlarmManager.shared.alarms) ?? []).filter { isCandidate($0.id) && $0.state == .alerting }.count
        logAlertButton("\(reason) timer=\(timerID.prefix(8)) ringing=\(ringing.count) stillRinging=\(after)")
        #endif
    }

    /// The tapped phase occurrence's alarm (and the single id 1.0.3 used for every phase).
    static func phaseAlarmIDs(timerID: String, globalIndex: Int) -> [UUID] {
        [phaseAlarmID(timerID: timerID, globalIndex: max(0, globalIndex)), alarmID(for: timerID)]
    }

    /// The annual slots that can hold the occurrence ending at `occurrenceEnd` (two per
    /// year; the year is read in UTC, so neighbouring years are included for the edges).
    static func annualAlarmIDs(timerID: String, around occurrenceEnd: Date) -> [UUID] {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .gmt
        let year = utc.component(.year, from: occurrenceEnd)
        return (year - 1...year + 1).flatMap { y in (0..<annualSlotsPerYear).map { annualAlarmID(timerID: timerID, year: y, slot: $0) } } + [alarmID(for: timerID)]
    }

    /// Whether `id` is any alarm this timer can have: the plain/legacy id, the TV backup,
    /// a yearly or repeat slot, or a phase occurrence within the shared format's limits.
    /// Reads the cached sets; nothing is rebuilt per call.
    static func isDerivedAlarm(_ id: UUID, of timerID: String) -> Bool {
        id == alarmID(for: timerID) || id == tvBackupID(for: timerID)
            || annualIDs(timerID: timerID).contains(id) || phaseIDs(timerID: timerID).contains(id)
    }

    /// Every phase occurrence id the shared format allows (64 × 99), cached per timer
    /// like `annualIDs`.
    private static func phaseIDs(timerID: String) -> Set<UUID> {
        if let cached = phaseIDCache.withLock({ $0[timerID] }) { return cached }
        let ids = Set((0..<TimerSequenceWire.maximumOccurrences).map { phaseAlarmID(timerID: timerID, globalIndex: $0) })
        phaseIDCache.withLock { $0[timerID] = ids }
        return ids
    }
    private static let phaseIDCache = OSAllocatedUnfairLock<[String: Set<UUID>]>(initialState: [:])

    #if DEBUG
    /// Device-check marker: what each alert-button action did (App Group, last 30).
    static let alertButtonLogKey = "debugAlertButtonLog"
    static func logAlertButton(_ line: String) {
        let defaults = appGroup
        var log = defaults?.stringArray(forKey: alertButtonLogKey) ?? []
        log.append("\(Date().formatted(date: .omitted, time: .standard)) \(line)")
        defaults?.set(Array(log.suffix(120)), forKey: alertButtonLogKey)
    }
    #endif

    /// Full teardown including every phase of a local sequence, whose draft can be
    /// larger than the shared wire format's limits.
    static func clear(_ payload: TimerPayload) {
        NotificationScheduler.cancel(id: payload.id)
        TimerStore.setAlarmKitArmed(id: payload.id, false)
        enqueue(payload.id) {
            NotificationScheduler.cancel(id: payload.id)
            TimerStore.setAlarmKitArmed(id: payload.id, false)
            await cancelAllAlarms(for: payload)
        }
    }

    // MARK: - Stray alarms

    /// Fire-and-forget `cancelStrayAlarms`, for launch / foreground. Skipped under
    /// XCTest: AlarmKit device tests schedule alarms for payloads they never save, and
    /// the test host's own launch would cancel them mid-test (the stray-alarm device
    /// test calls `cancelStrayAlarms` directly).
    static func sweepStrayAlarms() {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        Task {
            await cancelStrayAlarms()
            await TimerReminders.cancelOrphaned()
        }
    }

    /// Cancels AlarmKit alarms the store no longer explains. Nothing else ever looks
    /// at an alarm whose timer is gone: every reschedule starts from a stored payload.
    /// A *paused* stray is the visible case. It never fires and never expires, so its
    /// Lock Screen card (frozen time, dead ▶/⏭ — `LiveActivityActions.stored` finds no
    /// timer) would stay up indefinitely; likely what a weeks-old paused "Pomodoro"
    /// card on the owner's phone was (2026-11, unconfirmed). Ways a timer
    /// leaves the store without AlarmKit hearing about it: a delete in Messages, or a
    /// remote delete a Messages pull consumed (extensions can't reach AlarmKit, and the
    /// main app's pull never sees that deletion again); a store entry overwritten by
    /// an extension or the notification service so it's no longer paused while this
    /// phone's alarm still is.
    ///
    /// - No stored owner (by every id this file derives for a timer) → cancel.
    /// - Stored owner, but the alarm is `.paused` while the owner (projected to its
    ///   current phase) isn't paused → cancel, and re-arm the owner if it's still
    ///   running. A paused alarm only means something for a paused timer, and launch
    ///   never re-arms a finished one, so it'd stay forever.
    /// - `.alerting` alarms are left alone (the person dismisses those).
    /// - Skipped entirely if the store holds entries this build can't decode.
    ///
    /// Alarms are read before the store: every mutation path saves before it arms, so
    /// an alarm in this snapshot whose timer exists has that timer in the store read
    /// after it. Each cancel re-checks against a fresh store read, and an owned alarm's
    /// check runs on its timer's serializer, so it can't interleave with a reschedule
    /// (resume cancels and re-creates under the same id).
    @discardableResult
    static func cancelStrayAlarms() async -> [UUID] {
        // `hasStoredData`: an unreadable / never-written store reads as "zero timers",
        // which would make every alarm look ownerless.
        guard TimerStore.hasStoredData,
              let alarms = try? AlarmManager.shared.alarms, !alarms.isEmpty,
              let stored = TimerStore.loadAllIfComplete(),
              // Ready at's start alarms belong to plans: an unreadable plan would leave
              // its alarms looking ownerless.
              ReadyPlanStore.readsWhole() else { return [] }
        let owners = AlarmOwners(stored, plans: ReadyPlanStore.all())
        var cancelled: [UUID] = []
        for alarm in alarms where alarm.state != .alerting {
            let strayID = alarm.id
            if let ownerID = owners.owner(of: strayID) {
                guard alarm.state == .paused else { continue }
                let didCancel = OSAllocatedUnfairLock(initialState: false)
                await Serializer.shared.runAndWait(ownerID) {
                    guard (try? AlarmManager.shared.alarms)?.first(where: { $0.id == strayID })?.state == .paused,
                          let owner = TimerStore.loadAllIfComplete()?.first(where: { $0.id == ownerID })?.advancedSequence(),
                          !owner.isPaused else { return }
                    try? AlarmManager.shared.cancel(id: strayID)
                    didCancel.withLock { $0 = true }
                    // Still running: arm what it should have (inline — already on its queue).
                    if !owner.isFinished { await performReschedule(for: owner) }
                }
                if didCancel.withLock({ $0 }) {
                    print("AlarmController: cancelled paused alarm \(strayID) of unpaused timer \(ownerID)")
                    cancelled.append(strayID)
                }
            } else {
                // Re-read: the paused branch above awaits, and an orphan may have started
                // ringing meanwhile — ringing alarms are the person's to dismiss.
                guard let fresh = TimerStore.loadAllIfComplete(), AlarmOwners(fresh, plans: ReadyPlanStore.all()).owner(of: strayID) == nil,
                      let state = (try? AlarmManager.shared.alarms)?.first(where: { $0.id == strayID })?.state,
                      state != .alerting else { continue }
                // Counting down although it already fired: someone tapped Repeat on its
                // alert after the timer was pruned (finished > 24h). That's the person's
                // own restart — leave it (same test as `reconcileRepeat`).
                if state == .countdown, let fired = intendedEnd(for: strayID), fired <= Date() { continue }
                try? AlarmManager.shared.cancel(id: strayID)
                print("AlarmController: cancelled stray alarm \(strayID) (\(state)) — no stored timer owns it")
                cancelled.append(strayID)
            }
        }
        return cancelled
    }

    /// Which stored timer an alarm id belongs to: the plain/legacy id, each sequence
    /// phase occurrence, or a yearly slot (looked up in the cached `annualIDs` set
    /// rather than copied — that's ~20k ids per yearly countdown).
    private struct AlarmOwners {
        private var direct: [UUID: String] = [:]
        private var annualTimerIDs: [String] = []

        init(_ stored: [TimerPayload], plans: [ReadyPlan] = []) {
            // Settings' test alarm belongs to no stored timer but must still ring.
            direct[AlarmController.alarmID(for: AlarmController.testAlarmTimerID)] = AlarmController.testAlarmTimerID
            // Ready at: each item's start alarm belongs to its plan (never paused, so
            // the sweep's paused branch, which reads the timer store, never sees one).
            for plan in plans {
                for item in plan.items {
                    direct[AlarmController.planStartID(planID: plan.id, itemID: item.id)] = plan.id
                }
            }
            for payload in stored {
                direct[AlarmController.alarmID(for: payload.id)] = payload.id
                direct[AlarmController.tvBackupID(for: payload.id)] = payload.id
                if let sequence = payload.sequence {
                    for index in 0..<(sequence.phases.count * sequence.loopCount) {
                        direct[AlarmController.phaseAlarmID(timerID: payload.id, globalIndex: index)] = payload.id
                    }
                }
                if payload.recurrence != nil { annualTimerIDs.append(payload.id) }
            }
        }

        func owner(of id: UUID) -> String? {
            if let owner = direct[id] { return owner }
            return annualTimerIDs.first { AlarmController.annualIDs(timerID: $0).contains(id) }
        }
    }

    /// Folds an AlarmKit-side "Repeat" back into the local model: if the user tapped
    /// Repeat on a fired timer's panel, its alarm is counting down again while our copy
    /// still reads finished. Revive those payloads in place and return their ids; the
    /// caller persists and re-arms **only those** (calling `reschedule` re-aligns the
    /// alarm to the revived endDate, so the approximation here doesn't compound).
    /// Returns [] in the common case — don't touch the other timers.
    /// When AlarmKit's countdown for this alarm ends, from the Live Activity AlarmKit
    /// runs for it (the `Alarm` itself carries no end). nil when there's no card or it
    /// isn't counting down.
    static func countdownFireDate(alarmID: UUID) -> Date? {
        for activity in Activity<AlarmAttributes<TimerAlarmMetadata>>.activities where activity.content.state.alarmID == alarmID {
            if case .countdown(let countdown) = activity.content.state.mode { return countdown.fireDate }
        }
        return nil
    }

    static func reconcileRepeat(into timers: inout [TimerPayload]) -> [String] {
        guard let alarms = try? AlarmManager.shared.alarms else { return [] }
        var revivedIDs: [String] = []
        // A sequence-owning payload never reaches this via AlarmKit's "Repeat" (that
        // button is suppressed in scheduleAlarm for any sequence phase), so seeing one
        // `isFinished` here just means it hasn't been re-derived yet by
        // `advancedSequence` — which callers must run *before* this, not after. Only
        // treat it as legitimately "revive from an AlarmKit repeat" once the whole
        // sequence is exhausted.
        // A view-only share can't be repeated (the push would be refused); its alarm
        // is re-armed with an Open button instead — see `scheduleAlarm`.
        for index in timers.indices where timers[index].isFinished && timers[index].recurrence == nil
            && !TimerStore.isReadOnly(id: timers[index].id)
            && (timers[index].sequence == nil || timers[index].sequence!.loopIndex >= timers[index].sequence!.loopCount) {
            let id = alarmID(for: timers[index].id)
            guard let alarm = alarms.first(where: { $0.id == id }),
                  alarm.state == .countdown else { continue }
            // A panel Repeat only exists once the alarm has fired. One still counting
            // toward its original end is stale instead: the stored copy was finished
            // elsewhere (a remote Stop saved by the notification service or Messages,
            // neither of which can reach AlarmKit). Reviving it turned that Stop into a
            // Repeat for every participant. Cancel the stale alarm (queued, like every
            // reschedule; a finished plain payload just cancels). A missing record
            // (scheduled before 1.0.4) keeps the old behavior.
            if let intended = intendedEnd(for: id), intended > Date().addingTimeInterval(1) {
                reschedule(for: timers[index])
                continue
            }
            let length = alarm.countdownDuration?.postAlert ?? timers[index].duration
            // Its end is an instant on this clock: a floating celebration's zone moves here.
            var revived = timers[index].stampingCelebrationZone(.current)
            // The countdown started at the Repeat tap, maybe long before this foreground:
            // its own end, read from AlarmKit's card. "Now + length" made the copy end
            // late here and for everyone it syncs to, and the re-arm then moved the alarm
            // late too (audit 2026-12-17, A4). Without a card, the old guess.
            revived.endDate = countdownFireDate(alarmID: id) ?? Date().addingTimeInterval(length)
            revived.pausedRemaining = nil
            // A fresh run, like `repeated()`: the old run's extends don't count against it.
            revived.extraTime = 0
            // A user's Repeat, like every other mutation: stamped so it syncs and wins.
            revived.updatedAt = Date()
            timers[index] = revived
            revivedIDs.append(revived.id)
        }
        return revivedIDs
    }

    /// Folds a Repeat tapped on AlarmKit's alert into the store, for every path that can
    /// run with the app closed: the Lock Screen buttons, Siri, the Watch relay, the push
    /// handler, background refresh. Only the list's foreground did, so until Timer was
    /// opened the new run read as finished there: Pause on its card did nothing, Siri
    /// said "finished", the Watch refused, the widget's Repeat started a second run, and
    /// nobody else saw the Repeat (deeper audit G3). Saves and pushes each revived copy.
    @discardableResult
    static func foldPanelRepeats(ids: Set<String>? = nil) -> [TimerPayload] {
        var all = TimerStore.loadAll().filter { ids?.contains($0.id) ?? true }.map { $0.advancedSequence() }
        guard all.contains(where: { $0.isFinished }) else { return [] }
        let revivedIDs = reconcileRepeat(into: &all)
        let revived = all.filter { revivedIDs.contains($0.id) }
        for payload in revived {
            TimerStore.save(payload)
            CloudSyncController.pushUp(payload, action: "repeated")
        }
        if !revived.isEmpty {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .externalTimerStoreChange, object: nil)
                WatchSyncController.pushCurrentState()
            }
        }
        return revived
    }

    // MARK: - AlarmKit plumbing

    private enum ScheduleResult { case scheduled, limitReached, failed }

    // MARK: - Test my alarm (N2)

    /// The fixed id of Settings' test alarm. Never a stored timer, so it never shows in
    /// the list; the stray sweep treats it as owned (`AlarmOwners`) so it isn't cancelled
    /// before it rings.
    static let testAlarmTimerID = "sharedtimer.test-alarm"
    static var testAlarmID: UUID { alarmID(for: testAlarmTimerID) }

    /// Rings a real AlarmKit alarm in `seconds`, with the chosen tone, through the same
    /// `scheduleAlarm` every timer uses — so a person can see that a timer will actually
    /// ring before one matters. `.notAllowed` when full-screen alarms are off (asks
    /// first if never asked); `.failed` when AlarmKit refused it anyway.
    enum TestAlarmResult { case scheduled, notAllowed, failed }

    static func ringTestAlarm(in seconds: TimeInterval = 5) async -> TestAlarmResult {
        guard await ensureAuthorized() else { return .notAllowed }
        let id = alarmID(for: testAlarmTimerID)
        try? AlarmManager.shared.cancel(id: id)
        let test = TimerPayload(id: testAlarmTimerID, label: String(localized: "Test alarm"), duration: seconds,
                                alarmEnabled: true, vibrationEnabled: true)
        return await scheduleAlarm(for: test, id: id) == .scheduled ? .scheduled : .failed
    }

    /// `fixedAt` non-nil pins the alert to that date with a `duration`-long countdown
    /// before it (`schedule: .fixed`) — used for a pending sequence's first phase and
    /// for every pre-armed future phase occurrence; nil is the plain "count down
    /// `remaining` from now" config every running timer uses.
    private static func scheduleAlarm(for payload: TimerPayload, id: UUID, fixedAt: Date? = nil, tvBackup: Bool = false) async -> ScheduleResult {
        guard await ensureAuthorized() else { return .failed }

        // A sequence phase never gets AlarmKit's own built-in "Repeat": `.countdown`
        // behavior can only restart the SAME `postAlert` duration, which would
        // silently re-run the phase that just finished instead of advancing to the
        // next one. It still needs a real `secondaryButton`, though — an
        // `Alert(title:)` with no secondary button was confirmed on-device to not
        // present interactively at all outside the lock screen (see the `stopIntent`
        // note below for the related, now-fixed bug).
        //
        // `AlarmPresentation.Alert` has exactly one `secondaryButton` slot (the primary
        // Stop control is a fixed OS button — `Alert.stopButton` is deprecated/unused
        // in the current SDK, no label or action of ours) — so "Next" and "Cancel"
        // can't both be on screen. Instead this one button dynamically becomes
        // "Cancel" on the final phase of the final loop and "Next" otherwise, which
        // happens to satisfy the actual product requirement exactly: Next disabled/
        // hidden with only Cancel available once there's nothing left to advance to.
        // Cancelling mid-sequence (before the final phase) isn't available from this
        // alert — only the primary Stop, which just dismisses it; the following phases
        // keep ringing from the pre-armed window (performSequenceReschedule).
        let isFinalSequencePhase = payload.sequence.map {
            $0.phaseIndex == $0.phases.count - 1 && $0.loopIndex == $0.loopCount - 1
        } ?? false
        let readOnly = TimerStore.isReadOnly(id: payload.id)
        // The label goes into the alarm's attributes up to four times; a long typed or
        // pasted one (only link labels are capped) must not push them past ActivityKit's
        // 4 KB, as the custom card already clamps (LiveActivityController).
        let label = TimerPayload.clampedLabel(payload.label, maxBytes: 256)
        let alert: AlarmPresentation.Alert
        if readOnly {
            // View-only share: no button may change it (see OpenTimerAppIntent).
            alert = AlarmPresentation.Alert(title: LocalizedStringResource("\(label)"),
                secondaryButton: AlarmButton(text: "Open", textColor: .white, systemImageName: "arrow.up.forward.app"),
                secondaryButtonBehavior: .custom)
        } else if tvBackup {
            // Alert-only (no countdown), so AlarmKit's own `.countdown` Repeat isn't
            // available: the same Repeat through our intent.
            alert = AlarmPresentation.Alert(title: LocalizedStringResource("\(label)"),
                secondaryButton: AlarmButton(text: "Repeat", textColor: .white, systemImageName: "repeat"),
                secondaryButtonBehavior: .custom)
        } else if let recurrence = payload.recurrence {
            alert = AlarmPresentation.Alert(title: LocalizedStringResource("\(label)"),
                secondaryButton: AlarmButton(text: recurrence.frequency.nextTitle, textColor: .white, systemImageName: "calendar.badge.clock"),
                secondaryButtonBehavior: .custom)
        } else if payload.sequence != nil {
            let button = isFinalSequencePhase
                ? AlarmButton(text: "Cancel", textColor: .white, systemImageName: "xmark")
                : AlarmButton(text: "Next", textColor: .white, systemImageName: "forward.fill")
            alert = AlarmPresentation.Alert(
                title: LocalizedStringResource("\(label)"),
                secondaryButton: button,
                secondaryButtonBehavior: .custom
            )
        } else {
            // AlarmKit derives the Stop control from the alert itself; we only supply
            // the secondary "Repeat" button. `.countdown` behavior makes AlarmKit
            // restart the countdown (for `postAlert` seconds) with no intent of ours.
            let repeatButton = AlarmButton(text: "Repeat", textColor: .white, systemImageName: "repeat")
            alert = AlarmPresentation.Alert(
                title: LocalizedStringResource("\(label)"),
                secondaryButton: repeatButton,
                secondaryButtonBehavior: .countdown
            )
        }
        let countdown = AlarmPresentation.Countdown(
            title: LocalizedStringResource("\(label)")
        )
        // A Paused presentation is what lets `AlarmManager.pause(id:)` keep the alarm
        // (and its Live Activity, now with a Resume button) alive while the timer is
        // paused, instead of the alarm being cancelled — see `performReschedule`. No
        // `pauseButton` on Countdown: that would let the system pause the alarm without
        // running any of our code, desyncing TimerStore; our own Live Activity buttons
        // (LiveActivityIntents.swift) drive pause/resume instead.
        let paused = AlarmPresentation.Paused(
            title: LocalizedStringResource("\(label)"),
            resumeButton: AlarmButton(text: "Resume", textColor: .white, systemImageName: "play.fill")
        )
        let alertOnly = payload.recurrence != nil || tvBackup
        let presentation = alertOnly ? AlarmPresentation(alert: alert) : AlarmPresentation(alert: alert, countdown: countdown, paused: paused)

        let attributes = AlarmAttributes<TimerAlarmMetadata>(
            presentation: presentation,
            metadata: TimerAlarmMetadata(
                timerID: payload.id, label: label, kind: payload.kind,
                sequenceCaption: payload.sequenceCaption,
                phaseIndex: payload.sequenceGlobalIndex,
                isFinalPhase: payload.sequence == nil ? nil : isFinalSequencePhase,
                span: payload.span,
                isCelebration: payload.celebration != nil ? true : nil
            ),
            tintColor: payload.kind.accentColor
        )

        // preAlert from `remaining` so a resumed / extended timer fires at the right
        // moment; postAlert from `duration` so the panel's Repeat restarts the
        // *original* length, not whatever was left when it finished. The asymmetry is
        // deliberate.
        //
        // A pending sequence (isPending()) is the one exception: `remaining` there is
        // wait-plus-duration, and a plain `preAlert: remaining` countdown makes
        // AlarmKit's own Live Activity/Dynamic Island appear the instant this is
        // scheduled -- days before the sequence even starts, confirmed on device. Pin
        // the actual fire date instead with `schedule: .fixed(payload.endDate)`
        // (endDate is already start + phase 0's duration -- see composeSequence) and
        // keep `preAlert: payload.duration` so the countdown/Live Activity only
        // appears for the last `duration` seconds before that date, i.e. starting
        // right at the scheduled start. This combination isn't documented (beta API,
        // checked against the swiftinterface) -- confirmed on device that the alarm
        // rings at `endDate`, not `endDate + duration`; re-verify after an SDK change
        // (CLAUDE.md has the procedure).
        // `fixedAt` is the fire date; with a countdown, AlarmKit's fixed date may mean
        // the countdown's start instead (iOS 27 — see countdownScheduleDate).
        let scheduleOverride: Alarm.Schedule? = fixedAt.map {
            .fixed(alertOnly ? $0 : countdownScheduleDate(fireAt: $0, countdown: payload.duration))
        }
        // Loud alarm.caf when the alarm toggle is on; otherwise (vibration-only)
        // vibration_silent.caf — a digitally-silent .caf of the same format/duration.
        // AlarmKit's `sound:` param is non-optional and has no explicit "no sound"
        // case (checked against the real API — see the file header). Confirmed on a
        // physical device: the alert's system vibration isn't decoded from the audio
        // waveform, same as a regular notification's haptic firing independent of
        // which sound plays — a silent asset gets the full-screen alert + vibration +
        // Stop/Repeat panel with no audible tone, exactly as intended.
        // `stopIntent` (the PRIMARY Stop control's action) must stay nil — confirmed
        // on-device that a non-nil `stopIntent` makes AlarmKit treat the whole alarm as
        // background-resolvable: it ran the intent and dismissed itself the instant the
        // alarm fired, with no full-screen alert and no user interaction at all,
        // silently "cancelling" every sequence phase alert. That was the original
        // (wrong) home for the sequence-advance logic. `secondaryIntent` — checked
        // against the real AlarmKit `.swiftinterface`, a distinct parameter from
        // `stopIntent` — is the actual hook for "run this when the SEPARATE secondary
        // button is tapped" and is what `secondaryButtonBehavior: .custom` above
        // pairs with; unlike `stopIntent` it doesn't appear to suppress presentation.
        // Works with the app frontmost too: an earlier "unreliable" report was an
        // off-main SwiftUI state write, fixed by posting `.externalTimerStoreChange` on
        // the main actor (see CLAUDE.md). Runs whichever intent matches the button
        // built above: `EndSequenceIntent` on the final phase, `AdvanceSequenceIntent`
        // otherwise. If it doesn't stick, a sequence still advances correctly on next
        // app foreground (the `advancedSequence` re-derivation guarantee).
        var secondaryIntent: (any LiveActivityIntent)?
        if readOnly {
            secondaryIntent = OpenTimerAppIntent(timerID: payload.id)
        } else if tvBackup {
            secondaryIntent = RepeatTimerIntent(timerID: payload.id)
        } else if payload.recurrence != nil {
            secondaryIntent = AdvanceAnnualCountdownIntent(timerID: payload.id, occurrenceEnd: payload.endDate.timeIntervalSince1970)
        } else if payload.sequence != nil {
            secondaryIntent = isFinalSequencePhase
                ? EndSequenceIntent(timerID: payload.id)
                : AdvanceSequenceIntent(timerID: payload.id, phaseIndex: payload.sequenceGlobalIndex ?? -1)
        }
        let config: AlarmManager.AlarmConfiguration<TimerAlarmMetadata> = alertOnly
            ? .alarm(schedule: scheduleOverride, attributes: attributes, stopIntent: nil, secondaryIntent: secondaryIntent,
                     sound: .named(payload.alarmEnabled ? AlarmTone.selected.fileName : "vibration_silent.caf"))
            : AlarmManager.AlarmConfiguration<TimerAlarmMetadata>(
            countdownDuration: payload.recurrence == nil ? .init(preAlert: fixedAt != nil ? payload.duration : payload.remaining, postAlert: payload.duration) : nil,
            schedule: scheduleOverride,
            attributes: attributes,
            stopIntent: nil,
            secondaryIntent: secondaryIntent,
            sound: .named(payload.alarmEnabled ? AlarmTone.selected.fileName : "vibration_silent.caf")
        )

        do {
            _ = try await AlarmManager.shared.schedule(id: id, configuration: config)
            recordScheduled(signature: signature(of: payload) + (tvBackup ? "|tv" : ""), end: fixedAt ?? payload.endDate, for: id)
            #if DEBUG
            scheduledAlarmCount += 1
            #endif
            return .scheduled
        } catch AlarmManager.AlarmError.maximumLimitReached {
            print("AlarmController: AlarmKit alarm limit reached for \(payload.id)")
            return .limitReached
        } catch {
            print("AlarmController: schedule failed for \(payload.id): \(error)")
            return .failed
        }
    }

    #if DEBUG
    /// Device tests only: how many alarms were actually (re-)created — the alarm id is
    /// deterministic, so a kept alarm and a re-created one look identical otherwise.
    nonisolated(unsafe) static var scheduledAlarmCount = 0
    #endif

    private static func cancelAlarm(id: String) async {
        do { try AlarmManager.shared.cancel(id: alarmID(for: id)) }
        catch { /* not scheduled, or already fired and dismissed — nothing to do */ }
        // A yearly countdown stopped on another device arrives with `recurrence` nil and
        // lands on this plain path, so its annual slots must go too. Armed slots only
        // ever cover the next few occurrences (eight at most, plus a New Year's Eve extension), so a
        // few years around now is enough — `annualIDs` would hash ~20k ids per call.
        let existing = Set(((try? AlarmManager.shared.alarms) ?? []).map(\.id))
        guard !existing.isEmpty else { return }
        // Device-zone year, while slot ids use the recurrence's zone — the -1/+3 margin
        // absorbs that, so don't tighten it.
        let year = Calendar(identifier: .gregorian).component(.year, from: Date())
        let nearby = ((year - 1)...(year + 3)).flatMap { y in (0..<annualSlotsPerYear).map { annualAlarmID(timerID: id, year: y, slot: $0) } }
        for alarmID in Set(nearby).intersection(existing) { try? AlarmManager.shared.cancel(id: alarmID) }
    }

    /// Explicit cancel for `EndSequenceIntent`: every phase alarm of the sequence,
    /// including the one ringing right now (the user tapped its "Cancel"). Whatever
    /// state AlarmKit leaves a fired alarm in after its `.custom` secondary button
    /// resolves it, this makes sure it isn't left sitting in `.countdown` —
    /// `reconcileRepeat` treats an already-exhausted sequence with a live `.countdown`
    /// alarm as "user tapped the built-in Repeat" and would silently revive the very
    /// sequence this just ended, on next app open.
    static func cancelSequenceAlarms(for payload: TimerPayload) async {
        // Queued behind any in-flight reschedule for this id, which could otherwise
        // re-arm the phase alarms right after this cancel.
        await Serializer.shared.runAndWait(payload.id) {
            NotificationScheduler.cancel(id: payload.id)
            await cancelAllAlarms(for: payload)
        }
        TimerStore.setAlarmKitArmed(id: payload.id, false)
    }

    /// Cancels the legacy single-id alarm and, for a sequence, every phase
    /// occurrence's alarm — filtered against one `alarms` read so a long sequence
    /// doesn't issue `phases × loops` blind cancels.
    private static func cancelAllAlarms(for payload: TimerPayload) async {
        var ids: Set<UUID> = [alarmID(for: payload.id), tvBackupID(for: payload.id)]
        if let sequence = payload.sequence {
            let total = sequence.phases.count * sequence.loopCount
            ids.formUnion((0..<total).map { phaseAlarmID(timerID: payload.id, globalIndex: $0) })
        }
        // The yearly set is checked in place, not copied into `ids` (alerts F13).
        let annual = payload.recurrence != nil ? annualIDs(timerID: payload.id) : []
        for id in ((try? AlarmManager.shared.alarms) ?? []).map(\.id) where ids.contains(id) || annual.contains(id) {
            try? AlarmManager.shared.cancel(id: id)
        }
    }

    /// AlarmKit keys alarms by UUID; TimerPayload.id is a String (a UUID string for
    /// locally created timers, but a shared link can carry any id). Use it directly
    /// when it parses, else derive a stable UUID from its bytes.
    private static func alarmID(for timerID: String) -> UUID {
        if let uuid = UUID(uuidString: timerID) { return uuid }
        return derivedUUID(timerID)
    }

    /// One sequence phase occurrence's own alarm id — stable for a given timer id and
    /// global index (loopIndex * phases.count + phaseIndex), distinct per index and
    /// from the legacy `alarmID(for:)`.
    static func phaseAlarmID(timerID: String, globalIndex: Int) -> UUID {
        derivedUUID("\(timerID)#\(globalIndex)")
    }

    /// Name-based (SHA-256, version 5 layout) UUID from arbitrary text.
    // MARK: - Ready at start alarms (1.0.18)

    /// One alarm per waiting item, ringing at its planned start.
    static func planStartID(planID: String, itemID: String) -> UUID { derivedUUID("\(planID)#start#\(itemID)") }

    /// What arming a plan did: the items whose start has an alarm. Every other waiting
    /// item gets the notification with Start (`ReadyPlanNotifications`), whether alarms
    /// aren't allowed, AlarmKit's limit was reached or one alarm failed.
    struct PlanArmResult: Equatable, CustomStringConvertible {
        var authorized = true
        var limitReached = false
        var covered: Set<String> = []
        var description: String { "authorized \(authorized), limit \(limitReached), armed \(covered.count)" }
    }

    /// Arms a full alarm at each waiting item's planned start still ahead (owner's
    /// pick: a full alarm, whose Start begins that item's timer). Alarms for items
    /// started, removed or already past are cancelled. Runs on the plan's serializer.
    @discardableResult
    static func armPlanStarts(_ plan: ReadyPlan, now: Date = Date()) async -> PlanArmResult {
        let result = OSAllocatedUnfairLock<PlanArmResult>(initialState: PlanArmResult())
        await Serializer.shared.runAndWait("plan:" + plan.id) {
            let armed = await performPlanStarts(plan, now: now)
            result.withLock { $0 = armed }
        }
        return result.withLock { $0 }
    }

    private static func performPlanStarts(_ plan: ReadyPlan, now: Date) async -> PlanArmResult {
        let listed = Dictionary(((try? AlarmManager.shared.alarms) ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let wanted = plan.waiting.filter { plan.plannedStart(of: $0) > now.addingTimeInterval(1) }
        let wantedIDs = Set(wanted.map { planStartID(planID: plan.id, itemID: $0.id) })
        // Started, removed or late: their alarms go (a ringing one is the person's).
        for item in plan.items {
            let id = planStartID(planID: plan.id, itemID: item.id)
            if !wantedIDs.contains(id), let alarm = listed[id], alarm.state != .alerting { try? AlarmManager.shared.cancel(id: id) }
        }
        var result = PlanArmResult()
        guard !wanted.isEmpty else { return result }
        guard await ensureAuthorized() else { result.authorized = false; return result }
        for item in wanted {
            let id = planStartID(planID: plan.id, itemID: item.id)
            let start = plan.plannedStart(of: item)
            let signature = "start|\(item.label)|\(AlarmTone.selected.fileName)"
            // Kept when unchanged: same time and wording.
            let recorded: String? = record(signatureKey, for: id)
            if let alarm = listed[id], case .fixed(let fixed)? = alarm.schedule, abs(fixed.timeIntervalSince(start)) < 1,
               recorded == signature {
                result.covered.insert(item.id)
                continue
            }
            if listed[id] != nil { try? AlarmManager.shared.cancel(id: id) }
            switch await schedulePlanStart(plan: plan, item: item, id: id, at: start, signature: signature) {
            case .scheduled: result.covered.insert(item.id)
            case .limitReached: result.limitReached = true; return result
            case .failed: continue
            }
        }
        return result
    }

    /// An alert-only alarm at the item's start (the yearly countdown's proven shape):
    /// its secondary button is Start (`.custom` + `StartPlanItemIntent`); `stopIntent`
    /// stays nil, or AlarmKit resolves it without showing anything (see scheduleAlarm).
    private static func schedulePlanStart(plan: ReadyPlan, item: ReadyPlan.Item, id: UUID, at start: Date, signature: String) async -> ScheduleResult {
        let name = TimerPayload.clampedLabel(item.label.isEmpty ? String(localized: "Timer") : item.label, maxBytes: 200)
        let title = TimerPayload.clampedLabel(String(localized: "Start \(name)"), maxBytes: 256)
        let alert = AlarmPresentation.Alert(title: LocalizedStringResource("\(title)"),
            secondaryButton: AlarmButton(text: "Start", textColor: .white, systemImageName: "play.fill"),
            secondaryButtonBehavior: .custom)
        let attributes = AlarmAttributes<TimerAlarmMetadata>(
            presentation: AlarmPresentation(alert: alert),
            metadata: TimerAlarmMetadata(timerID: item.timerID, label: title, kind: .timer, span: item.duration),
            tintColor: TimerKind.timer.accentColor)
        let config: AlarmManager.AlarmConfiguration<TimerAlarmMetadata> = .alarm(
            schedule: .fixed(start), attributes: attributes, stopIntent: nil,
            secondaryIntent: StartPlanItemIntent(planID: plan.id, itemID: item.id),
            sound: .named(AlarmTone.selected.fileName))
        do {
            _ = try await AlarmManager.shared.schedule(id: id, configuration: config)
            recordScheduled(signature: signature, end: start, for: id)
            return .scheduled
        } catch AlarmManager.AlarmError.maximumLimitReached {
            print("AlarmController: AlarmKit alarm limit reached for plan \(plan.id)")
            return .limitReached
        } catch {
            print("AlarmController: plan start failed for \(plan.id): \(error)")
            return .failed
        }
    }

    /// Cancels every start alarm of a plan (deleted), or of one item (started in the
    /// app before its alarm rang). A ringing one too: the plan or item is gone.
    static func cancelPlanStarts(planID: String, itemIDs: [String]) async {
        await Serializer.shared.runAndWait("plan:" + planID) {
            for itemID in itemIDs { try? AlarmManager.shared.cancel(id: planStartID(planID: planID, itemID: itemID)) }
        }
    }

    private static func derivedUUID(_ text: String) -> UUID {
        let d = Array(SHA256.hash(data: Data(text.utf8)))  // 32 bytes
        let bytes: uuid_t = (d[0], d[1], d[2], d[3], d[4], d[5],
                             (d[6] & 0x0F) | 0x50, d[7],
                             (d[8] & 0x3F) | 0x80, d[9],
                             d[10], d[11], d[12], d[13], d[14], d[15])
        return UUID(uuid: bytes)
    }

    // MARK: - Per-id serialization

    /// Queues `work` behind everything already queued for `id`, in *call* order: the
    /// chaining happens synchronously under a lock at call time. The previous version
    /// hopped each call through its own unstructured `Task` before reaching an actor,
    /// and the order those Tasks reach it isn't specified — a `reschedule` quickly
    /// followed by `clear` (a fast change-then-delete) could run in reverse and leave
    /// an alarm armed for a deleted timer.
    @discardableResult
    private static func enqueue(_ id: String, _ work: @escaping @Sendable () async -> Void) -> Task<Void, Never> {
        Serializer.shared.enqueue(id, work)
    }

    private final class Serializer: @unchecked Sendable {
        static let shared = Serializer()
        private let lock = NSLock()
        private var tail: [String: Task<Void, Never>] = [:]

        func enqueue(_ id: String, _ work: @escaping @Sendable () async -> Void) -> Task<Void, Never> {
            lock.lock()
            defer { lock.unlock() }
            let previous = tail[id]
            let task = Task {
                await previous?.value
                await work()
            }
            tail[id] = task
            Task { [weak self] in
                await task.value
                self?.clear(id, ifTail: task)
            }
            return task
        }

        /// Same queue as `enqueue`, but returns only once `work` has finished — for
        /// `rescheduleAwaiting`.
        func runAndWait(_ id: String, _ work: @escaping @Sendable () async -> Void) async {
            await enqueue(id, work).value
        }

        private func clear(_ id: String, ifTail task: Task<Void, Never>) {
            lock.lock()
            defer { lock.unlock() }
            if tail[id] == task { tail[id] = nil }
        }
    }
}
