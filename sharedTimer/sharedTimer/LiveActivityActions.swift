//
//  LiveActivityActions.swift
//  sharedTimer
//
//  The real work behind every `LiveActivityIntent` in Shared/LiveActivityIntents.swift
//  — Lock Screen / Dynamic Island buttons and the AlarmKit alert's Next/Cancel. The
//  system runs those intents in this (the app's) process, so they can reach
//  TimerStore, AlarmController and the sync controllers. The widget target compiles a
//  no-op stub with the same name instead (sharedTimerWidget/LiveActivityActions.swift).
//
//  Every action follows the same rules, each learned on device (see CLAUDE.md):
//  - Await the rescheduling (`TimerArming.armAwaiting` / `rescheduleAwaiting`), never
//    the fire-and-forget `reschedule` — the system may tear the intent down the instant
//    `perform()` returns, before a detached Task gets to talk to AlarmKit.
//  - The mutation bypasses ContentView's own mutation path (it writes straight to
//    TimerStore), so post `.externalTimerStoreChange` — or a foregrounded app keeps
//    showing stale state. And post it from the main actor: `perform()` runs off the
//    main thread, and NotificationCenter delivers on the posting thread, so posting
//    there made ContentView's `@State` write happen off-main (undefined behavior that
//    looked like "the button did nothing").
//  - Post it right after the save, before the slow awaits (AlarmKit, CloudKit,
//    Spotlight): the detail screen showed the old occurrence until all of them
//    answered — never, in the simulator, where Spotlight doesn't — and a tap in that
//    gap acted on the stale copy.
//

import AppIntents
import Foundation
import UserNotifications

enum LiveActivityActions {

    /// Idempotent: the toggle sends the desired state, so a double tap or a stale
    /// card can't flip it the wrong way.
    static func setPaused(timerID: String, paused: Bool) async {
        guard let payload = await stored(timerID), !payload.isFinished, !payload.isPending() else { return await refreshUI() }
        guard payload.isPaused != paused else {
            // Already that way here: the card was stale — e.g. a remote pause the
            // notification service saved but can't apply to AlarmKit or the card. Re-arm
            // so both catch up (an unchanged alarm is kept, not re-created).
            await TimerArming.armAwaiting(payload)
            return await refreshUI()
        }
        let updated = paused ? payload.paused() : payload.resumed()
        await commit(updated, action: paused ? "paused" : "resumed")
    }

    /// "+1:00" and its menu on Show on Screen's controls half (iPhone Duo): the detail
    /// screen's extend, through this path. Plain timers and countdowns only; never a
    /// finished, pending or paused-at-zero one.
    static func extend(timerID: String, by interval: TimeInterval) async {
        guard interval > 0, let payload = await stored(timerID), payload.sequence == nil,
              !payload.isFinished, !payload.isPending() else { return await refreshUI() }
        await commit(payload.extended(by: interval), action: "extended")
    }

    /// Ends a plain timer/countdown right now, without alerting — it reads Finished
    /// in the app (Repeat available), it isn't deleted. On a sequence (only reachable
    /// from the custom Live Activity, where there's no Next/Cancel pair) it ends the
    /// whole sequence, same as `endSequence`.
    static func stop(timerID: String) async {
        guard let payload = await stored(timerID) else { return await refreshUI() }
        guard !payload.isFinished else {
            // Already finished here (a remote Stop the notification service saved): the
            // card and alarm are stale. Bring them in line instead of doing nothing —
            // a finished payload's reschedule only cancels.
            await AlarmController.rescheduleAwaiting(for: payload)
            TimerReminders.cancel(id: payload.id)
            await LiveActivityController.endAwaiting(id: payload.id)
            return await refreshUI()
        }
        // A scheduled run hasn't started: a card shown ahead of its start must not
        // cancel it for everyone it's shared with (audit, Live Activity #4), as Pause
        // refuses it too.
        if payload.isPending() { return await refreshUI() }
        if payload.sequence != nil {
            return await endSequence(timerID: timerID)
        }
        // A repeating countdown's ✕ skips this occurrence and keeps the series (owner's
        // call, 2026-11-27): it used to end the whole series for everyone, with no undo,
        // from one tap on a widget or card. Ending the series stays an in-app choice
        // (Edit → Repeat → Never, or Delete).
        if let skipped = payload.skippingOccurrence(endingAt: payload.endDate) {
            return await commit(skipped, action: "advanced")
        }
        var updated = payload.stampingCelebrationZone(.current)
        updated.recurrence = nil
        updated.endDate = Date()
        updated.pausedRemaining = nil
        updated.updatedAt = Date()
        // A deliberate stop is already "acknowledged" — never let the in-app
        // vibration fallback buzz for it on next open. (save() clears this flag, so
        // set it after.)
        if payload.recurrence != nil { await AlarmController.cancelSequenceAlarms(for: payload) }
        TimerStore.save(updated)
        let push = CloudSyncController.reservePush(updated, action: "stopped")
        defer { push.open() }
        TimerStore.acknowledgeFinish(id: updated.id)
        await showChange()
        await AlarmController.rescheduleAwaiting(for: updated)
        // Not `armAwaiting` (that would start a card): just drop the heads-up reminders,
        // which otherwise still fired after a ✕ Stop.
        TimerReminders.cancel(id: updated.id)
        await LiveActivityController.endAwaiting(id: updated.id)
        await push.send()
        WatchSyncController.pushCurrentState()
        await reindex()
    }

    /// "Next" on a sequence phase's alert or Live Activity. `phaseIndex` is the global
    /// index of the phase whose alert/card carried the button (-1 = the stored phase —
    /// also what 1.0.3-scheduled alarms decode to). Uses `materializingPhase`, never
    /// `advancedSequence` — see AdvanceSequenceIntent's doc comment.
    static func advanceSequence(timerID: String, phaseIndex: Int) async {
        // The alert this was tapped on goes away first, whatever happens next — the
        // stored copy may already be past that phase (the app's clock got there first),
        // or gone. A card/widget Next (nothing ringing) finds nothing to end.
        if phaseIndex >= 0 {
            await AlarmController.dismissRinging(timerID: timerID, ids: AlarmController.phaseAlarmIDs(timerID: timerID, globalIndex: phaseIndex), reason: "next")
        }
        guard let payload = await stored(timerID, project: false), let storedIndex = payload.sequenceGlobalIndex else { return await refreshUI() }
        if phaseIndex < 0 {
            // Alarms from 1.0.3 carry no index: the stored phase's alarm.
            await AlarmController.dismissRinging(timerID: timerID, ids: AlarmController.phaseAlarmIDs(timerID: timerID, globalIndex: storedIndex), reason: "next-legacy")
        }
        let tappedIndex = phaseIndex >= 0 ? phaseIndex : storedIndex
        guard tappedIndex >= storedIndex else { return await refreshUI() }
        var advanced = payload.materializingPhase(globalIndex: tappedIndex + 1, startingAt: Date())
        // "Next" on a paused card starts the next phase running.
        advanced.pausedRemaining = nil
        advanced.scheduledStartDate = nil
        if advanced.sequence!.loopIndex >= advanced.sequence!.loopCount { advanced.endDate = Date() }
        TimerStore.save(advanced)
        let push = CloudSyncController.reservePush(advanced, action: "advanced")
        defer { push.open() }
        await showChange()
        await TimerArming.armAwaiting(advanced)
        await push.send()
        WatchSyncController.pushCurrentState()
        await reindex()
    }

    /// "Cancel" on the final phase — marks the sequence exhausted (`loopIndex =
    /// loopCount`, the convention `advancedSequence` uses when one runs out on its
    /// own) and tears down every phase alarm, including the one ringing now.
    static func endSequence(timerID: String) async {
        // Cancel on the final phase's alert: end it even if the timer is gone meanwhile.
        await AlarmController.dismissRinging(timerID: timerID, reason: "cancel")
        guard var payload = await stored(timerID), var sequence = payload.sequence else { return await refreshUI() }
        sequence.phaseIndex = 0  // same exhausted shape as advancedSequence
        sequence.loopIndex = sequence.loopCount
        payload.sequence = sequence
        payload.pausedRemaining = nil
        payload.scheduledStartDate = nil
        payload.endDate = Date()
        payload.updatedAt = payload.endDate
        // A deliberate cancel never rings locally or on a receiving device. Repeat
        // restores the original phase toggles from the preserved phase definitions.
        payload.alarmEnabled = false
        payload.vibrationEnabled = false
        TimerStore.save(payload)
        let push = CloudSyncController.reservePush(payload, action: "cancelled")
        defer { push.open() }
        TimerStore.acknowledgeFinish(id: timerID)
        await showChange()
        NotificationScheduler.cancel(id: timerID)
        TimerReminders.cancel(id: timerID)
        await AlarmController.cancelSequenceAlarms(for: payload)
        await LiveActivityController.endAwaiting(id: timerID)
        await push.send()
        WatchSyncController.pushCurrentState()
        await reindex()
    }

    static func advanceAnnual(timerID: String, occurrenceEnd: Double) async {
        // "Next Year"/"Next Week"… on the ringing alert (or the detail screen while it
        // rings): end that occurrence's alert first — the rollover keeps a ringing slot,
        // and a second tap (already skipped) used to leave it ringing.
        if occurrenceEnd.isFinite, abs(occurrenceEnd) <= 253_402_300_799 {
            await AlarmController.dismissRinging(timerID: timerID, ids: AlarmController.annualAlarmIDs(timerID: timerID, around: Date(timeIntervalSince1970: occurrenceEnd)), reason: "next-occurrence")
        }
        // This clock's reading of a floating celebration, without rolling past the
        // occurrence the button belongs to.
        guard let payload = await stored(timerID, project: false)?.projectedCelebration(),
              occurrenceEnd.isFinite, abs(occurrenceEnd) <= 253_402_300_799,
              let skipped = payload.skippingOccurrence(endingAt: Date(timeIntervalSince1970: occurrenceEnd)) else { return await refreshUI() }
        await commit(skipped, action: "advanced")
    }

    /// "Open" on a view-only timer's alert: the app opens, and the alert ends — it can't
    /// change the timer, but leaving it ringing over the app made no sense.
    static func dismissAlert(timerID: String) async {
        guard !timerID.isEmpty else { return }  // alarms armed before 1.0.9 carry no id
        await AlarmController.dismissRinging(timerID: timerID, reason: "open")
    }

    /// Widget "Repeat" on a finished timer — same mutation as the app's Repeat.
    static func repeatTimer(timerID: String) async {
        guard let payload = await stored(timerID), payload.isFinished else { return await refreshUI() }
        await commit(payload.repeated(), action: "repeated")
    }

    /// Control Center / Action button / Quick Action: start a recent timer now.
    static func startRecent(id: String) async {
        let recents = RecentTimersStore.all()
        let recent = recents.first { $0.id == id } ?? recents.first
        let payload = recent?.payload()
            ?? TimerPayload.compose(label: String(localized: "Timer"), kind: .timer, minutes: 5, targetDate: Date())
        TimerStore.setWidgetFocus(id: payload.id)
        if let key = recent?.id ?? RecentTimer.key(for: payload) {
            TimerTagStore.update { $0.adopt(timerID: payload.id, recentKey: key) }
            TimerPhotos.adopt(timerID: payload.id, recentKey: key)
        }
        TimerStore.save(payload)
        await showChange()
        await TimerArming.armAwaiting(payload)
        if let recent { RecentTimersStore.record(recent) } else { RecentTimersStore.record(payload) }
        await RecentTimersSync.refresh()
        WatchSyncController.pushCurrentState()
        announceStarted(payload)
        // Uploaded only with "Sync with iCloud" on, like a timer started in the app.
        await CloudSyncController.pushUpAwaiting(payload, action: "started")
        await reindex()
    }

    /// Ready at (1.0.18): Start on an item's start alarm, or in the plan screen. Makes
    /// the item's timer (its fixed id) and arms it like any new timer; nothing when the
    /// item already started or the plan is gone.
    static func startPlanItem(planID: String, itemID: String) async {
        guard let payload = ReadyPlanStore.start(planID: planID, itemID: itemID) else {
            await showChange()
            return
        }
        // Saved before any await: the item is marked started, and an intent can be torn
        // down at an await, which would leave it started with no timer.
        TimerStore.setWidgetFocus(id: payload.id)
        TimerStore.save(payload)
        // Started before its alarm rang (the app's Start now): that alarm goes.
        ReadyPlanNotifications.cancel(planID: planID, itemID: itemID)
        await AlarmController.cancelPlanStarts(planID: planID, itemIDs: [itemID])
        await showChange()
        await TimerArming.armAwaiting(payload)
        WatchSyncController.pushCurrentState()
        // Uploaded only with "Sync with iCloud" on, like a timer started in the app.
        await CloudSyncController.pushUpAwaiting(payload, action: "started")
        await reindex()
    }

    /// A Control Center / Action button tap has no visible result of its own — the
    /// app never opens. Confirm with a brief, silent banner ("Pasta started · ends
    /// 1:05 PM"), replaced (same identifier) if the control is tapped again.
    private static func announceStarted(_ payload: TimerPayload) {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "\(payload.label) started")
        content.body = String(localized: "\(RecentTimer.lengthText(payload.duration)) · ends \(payload.endDate.formatted(date: .omitted, time: .shortened))")
        content.sound = nil
        content.categoryIdentifier = startedCategoryID
        content.interruptionLevel = .active
        let request = UNNotificationRequest(identifier: "recent-timer-started", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    /// Opts the start confirmation into a foreground banner too (AppDelegate.willPresent).
    static let startedCategoryID = "SHAREDTIMER_TIMER_STARTED"

    // MARK: - Helpers

    /// Every action goes through here first, so it also records the widget focus (see
    /// TimerStore.setWidgetFocus) before the mutation's save reloads the widgets.
    /// Projected to the current sequence phase / yearly occurrence, like Siri's path —
    /// otherwise Pause/Stop on a phase the app never caught up to read it as finished
    /// and did nothing. `project: false` for Next and Next Year, which act on the
    /// stored occurrence the tapped alert belongs to.
    private static func stored(_ timerID: String, project: Bool = true) async -> TimerPayload? {
        TimerStore.setWidgetFocus(id: timerID)
        // Every action here changes the timer, which a view-only share can't — treat it
        // as absent (the buttons are hidden for it anyway; a stale card could still tap).
        guard !TimerStore.isReadOnly(id: timerID) else { return nil }
        // A Repeat on the alert while Timer was closed: the run it started (G3).
        AlarmController.foldPanelRepeats(ids: [timerID])
        guard let payload = TimerStore.loadAll().first(where: { $0.id == timerID }) else {
            // A card whose timer is gone (deleted in Messages, say — extensions can't
            // reach AlarmKit): its buttons did nothing and a paused card stayed forever.
            // Clear its alarms and card — only when the store was fully readable, so a
            // newer build's timer isn't mistaken for a missing one.
            if TimerStore.hasStoredData, let all = TimerStore.loadAllIfComplete(), !all.contains(where: { $0.id == timerID }) {
                await AlarmController.clearAwaiting(id: timerID)
                TimerReminders.cancel(id: timerID)
                await LiveActivityController.endAwaiting(id: timerID)
            }
            return nil
        }
        return project ? payload.advancedSequence() : payload
    }

    private static func commit(_ updated: TimerPayload, action: String) async {
        TimerStore.save(updated)
        let push = CloudSyncController.reservePush(updated, action: action)
        defer { push.open() }
        await showChange()
        // A button tap is a person's change: end an earlier occurrence still ringing.
        await AlarmController.dismissRinging(timerID: updated.id, reason: "change")
        // The newest stored copy: two taps close together each armed the one they made.
        // Deleted meanwhile: nothing to arm (re-arming re-created an alarm the delete
        // had just cleared; re-audit, Watch #5).
        await TimerArming.armIfStillStored(id: updated.id)
        await push.send()
        WatchSyncController.pushCurrentState()
        await reindex()
    }

    /// Nothing changed here (or it's already shown): show the stored state, then index.
    private static func refreshUI() async {
        await showChange()
        await reindex()
    }

    /// The open app (list, detail screen) and an open Siri/Spotlight timer card
    /// (TimerSnippet.swift) show the stored state — right after the save, never behind
    /// an await on AlarmKit, CloudKit or Spotlight (see the header).
    private static func showChange() async {
        TimerStatusSnippetIntent.reload()
        await MainActor.run {
            NotificationCenter.default.post(name: .externalTimerStoreChange, object: nil)
            // Siri's list of timer names: a timer started or renamed from Control Center
            // with the app closed wasn't known to "Pause Pasta" (audit, Siri #5).
            TimerShortcuts.updateAppShortcutParameters()
        }
    }

    /// Last: awaited so the intent isn't torn down before Spotlight has the change.
    private static func reindex() async {
        await TimerSpotlightIndex.shared.refreshAwaiting()
    }
}
