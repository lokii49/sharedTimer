//
//  TimerArming.swift
//  sharedTimer
//
//  The one "arm this payload's finish alert" sequence every main-app mutation path
//  runs after `TimerStore.save` — ContentView, AppDelegate (CloudKit push + the
//  vibration-fallback notification's Repeat), WatchSyncController's relay, and the
//  App Intents. Used to be re-inlined at each of those sites; keep it here so a change
//  to the routing (see AlarmController.ownsAlert) lands everywhere at once.
//  Also the teardown for a timer deleted elsewhere, which both pull handlers run.
//
//  Main app target only (reaches AlarmController). Like AlarmController, never call it
//  from TimerStore.swift.
//

import Foundation

enum TimerArming {
    /// AlarmKit alarm when either toggle is on, local notification when both are off
    /// (AlarmController picks), plus the custom Live Activity only for that both-off
    /// case — AlarmKit runs its own Live Activity whenever it owns the alert, so
    /// starting ours too would double it up (the "too many Live Activities" bug).
    /// Paused/expired payloads are handled inside `reschedule`.
    static func arm(_ payload: TimerPayload) {
        AlarmController.reschedule(for: payload)
        armLiveActivity(for: payload)
        TimerReminders.sync(payload)
    }

    /// Same as `arm`, but awaits the (re)scheduling — for an intent's `perform()`, which
    /// the system may tear down the instant it returns (see CLAUDE.md,
    /// `rescheduleAwaiting`).
    /// Arms the newest stored copy, or nothing when the timer was deleted meanwhile:
    /// arming the copy in hand re-created an alarm the delete had just cleared
    /// (re-audit, Watch #5). The Watch relay, Siri and Live Activity actions use it.
    /// Returns whether it armed.
    @discardableResult
    static func armIfStillStored(id: String) async -> Bool {
        guard let newest = TimerStore.loadAll().first(where: { $0.id == id }) else { return false }
        await armAwaiting(newest)
        return true
    }

    static func armAwaiting(_ payload: TimerPayload) async {
        await AlarmController.rescheduleAwaiting(for: payload)
        await TimerReminders.syncAwaiting(payload)
        // Awaited too: a Live Activity button's intent returned before the card was
        // updated or ended, and could be torn down first.
        if !AlarmController.usesCustomCard(for: payload) {
            await LiveActivityController.endAwaiting(id: payload.id)
            CardMemory.forget(id: payload.id)
        } else if payload.isPaused {
            await LiveActivityController.updateAwaiting(for: payload)
        } else {
            await LiveActivityController.startAwaiting(for: payload)
        }
    }

    /// A timer whose record was deleted elsewhere (a pull reported it gone): the stored
    /// copy, its link (a link left behind made a re-imported snapshot of it read as
    /// shared, with pushes failing silently), reminders, alarms and card. Run by
    /// ContentView's pull; the push handler uses `removeDeletedAwaiting`.
    static func removeDeleted(id: String) {
        TimerStore.delete(id: id)
        CloudLinkStore.remove(timerID: id)
        TimerReminders.cancel(id: id)
        AlarmController.clear(id: id)
        LiveActivityController.end(id: id)
    }

    /// Same as `removeDeleted`, awaited: iOS may suspend the app as soon as the push
    /// handler's completion runs.
    static func removeDeletedAwaiting(id: String) async {
        TimerStore.delete(id: id)
        CloudLinkStore.remove(timerID: id)
        TimerReminders.cancel(id: id)
        await AlarmController.clearAwaiting(id: id)
        await LiveActivityController.endAwaiting(id: id)
    }

    private static func armLiveActivity(for payload: TimerPayload) {
        guard AlarmController.usesCustomCard(for: payload) else {
            // Not ours to run here — but the Messages extension may have started one for
            // this same id before the main app armed AlarmKit; end it so the two don't
            // double up. A no-op when there's none.
            LiveActivityController.end(id: payload.id)
            // Ended by the app, not swiped away: a quiet phase after this one gets its
            // card again (alarms audit #2).
            CardMemory.forget(id: payload.id)
            return
        }
        if payload.isPaused {
            LiveActivityController.update(for: payload)
        } else {
            LiveActivityController.start(for: payload)
        }
    }
}
