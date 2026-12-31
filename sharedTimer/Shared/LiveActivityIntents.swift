//
//  LiveActivityIntents.swift
//  Shared
//
//  Every `LiveActivityIntent` a Live Activity / AlarmKit alert can fire. Compiled by
//  sharedTimer AND sharedTimerWidget (excluded from the Clip and Messages targets in
//  the project's Shared exception sets): the widget needs the types to build its
//  `Button(intent:)`s, but the system always runs a `LiveActivityIntent`'s `perform()`
//  in the *app's* process. So `perform()` only forwards to `LiveActivityActions`, which
//  has two same-named definitions — the real one in sharedTimer/LiveActivityActions.swift
//  (TimerStore + AlarmController + sync), and a no-op stub in
//  sharedTimerWidget/LiveActivityActions.swift that exists only so this file compiles
//  there (AlarmController/CloudKit must never be reachable from the widget).
//

import AppIntents
import Foundation

/// Pause ⇄ Resume on the Live Activities and home-screen widgets. Carries the
/// *desired* state (`paused`), so it's idempotent — a double tap or a stale card can't
/// flip it the wrong way. A plain `LiveActivityIntent` behind a `Button(intent:)`,
/// deliberately NOT a `SetValueIntent` behind `Toggle(isOn:intent:)`: that combination
/// rendered fine but never paused anything on device (tried in 7845948/bc87c84) — most
/// likely the toggle path performed the intent in the widget extension, where
/// LiveActivityActions is a no-op stub. Instant feedback comes from
/// `.invalidatableContent()` on the widgets' time display instead.
struct SetTimerPausedIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Pause or Resume Timer"
    /// Button-only (Live Activity, widget, alarm alert): hidden from Shortcuts and
    /// Spotlight, where it showed as a duplicate of the Siri intents with a raw
    /// "Timer ID" field. Buttons still run it, like the snippet's "Add a Minute"
    /// (also non-discoverable); AlarmKit's alert button is a device check (1.0.9).
    static let isDiscoverable = false

    @Parameter(title: "Timer ID") var timerID: String
    @Parameter(title: "Paused") var paused: Bool

    init() {
        self.timerID = ""
        self.paused = false
    }
    init(timerID: String, paused: Bool) {
        self.timerID = timerID
        self.paused = paused
    }

    func perform() async throws -> some IntentResult {
        await LiveActivityActions.setPaused(timerID: timerID, paused: paused)
        return .result()
    }
}

/// Lock-screen / Dynamic Island ✕ button for a plain timer/countdown (sequences get
/// Next/Cancel instead): ends it now, silently — it moves to Finished in the app with
/// Repeat available, it is NOT deleted.
struct StopTimerIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Stop Timer"
    /// Button-only (Live Activity, widget, alarm alert): hidden from Shortcuts and
    /// Spotlight, where it showed as a duplicate of the Siri intents with a raw
    /// "Timer ID" field. Buttons still run it, like the snippet's "Add a Minute"
    /// (also non-discoverable); AlarmKit's alert button is a device check (1.0.9).
    static let isDiscoverable = false

    @Parameter(title: "Timer ID") var timerID: String

    init() { self.timerID = "" }
    init(timerID: String) { self.timerID = timerID }

    func perform() async throws -> some IntentResult {
        await LiveActivityActions.stop(timerID: timerID)
        return .result()
    }
}

/// Home-screen widget "Repeat" on a finished timer — restarts it in place (same id,
/// original length; a sequence restarts at phase 0), like the app's own Repeat.
struct RepeatTimerIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Repeat Timer"
    /// Button-only (Live Activity, widget, alarm alert): hidden from Shortcuts and
    /// Spotlight, where it showed as a duplicate of the Siri intents with a raw
    /// "Timer ID" field. Buttons still run it, like the snippet's "Add a Minute"
    /// (also non-discoverable); AlarmKit's alert button is a device check (1.0.9).
    static let isDiscoverable = false

    @Parameter(title: "Timer ID") var timerID: String

    init() { self.timerID = "" }
    init(timerID: String) { self.timerID = timerID }

    func perform() async throws -> some IntentResult {
        await LiveActivityActions.repeatTimer(timerID: timerID)
        return .result()
    }
}

/// Control Center / Action button control and the home-screen Quick Actions: starts a
/// recent timer (RecentTimersStore) without opening the app. A `LiveActivityIntent`
/// for the same reason as everything else in this file — the system runs it in the
/// app's process, where AlarmKit is available (it isn't in the widget extension that
/// hosts the control). Empty `recentID` = the most recent one (or a 5-minute "Timer"
/// when there's no history yet).
struct StartRecentTimerIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Start Recent Timer"

    @Parameter(title: "Recent", default: "") var recentID: String

    init() { self.recentID = "" }
    init(recentID: String) { self.recentID = recentID }

    func perform() async throws -> some IntentResult {
        await LiveActivityActions.startRecent(id: recentID)
        return .result()
    }
}

/// AlarmKit `secondaryIntent` for a Ready at start alarm (1.0.18): Start begins that
/// item's timer without opening the app. Idempotent: the item's timer id is fixed and
/// the plan marks it started under a lock, so a second tap (or the app's Start) makes
/// nothing more. Like every intent here, it runs in the app's process and awaits its
/// arming (LiveActivityActions).
struct StartPlanItemIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Start Plan Item"
    static let isDiscoverable = false

    @Parameter(title: "Plan") var planID: String
    @Parameter(title: "Item") var itemID: String

    init() { self.planID = ""; self.itemID = "" }
    init(planID: String, itemID: String) { self.planID = planID; self.itemID = itemID }

    func perform() async throws -> some IntentResult {
        await LiveActivityActions.startPlanItem(planID: planID, itemID: itemID)
        return .result()
    }
}

/// AlarmKit `secondaryIntent` for a sequence phase's alarm — paired with
/// `secondaryButtonBehavior: .custom` on its `AlarmPresentation.Alert` (see
/// `AlarmController.scheduleAlarm`), not `stopIntent`: those are distinct parameters
/// on `AlarmConfiguration`, and the earlier version of this wired to `stopIntent`
/// instead, which made AlarmKit silently skip the interactive alert entirely — see
/// CLAUDE.md. A `LiveActivityIntent` runs in-process without opening any UI, same
/// mechanism Live Activity buttons use elsewhere on iOS: when the user taps "Next" on
/// a mid-sequence phase's fired alert, this advances to the next phase and arms its
/// alert without the app ever coming to the foreground.
///
/// Must call `AlarmController.rescheduleAwaiting`, not the fire-and-forget
/// `reschedule` — confirmed on device that calling `reschedule` and returning
/// immediately never actually armed the next phase's alarm: `reschedule` only kicks
/// off a detached Task and returns, which is fine while the app process stays alive on
/// its own, but here the system may tear down this intent's execution the instant
/// `perform()` returns, before that detached Task gets to run `AlarmManager.schedule`
/// at all. `rescheduleAwaiting` runs the same work inline and is awaited here instead.
///
/// Uses `TimerPayload.steppedToNextPhase()`, not `advancedSequence()` — confirmed on
/// device that reusing the date-based re-derivation function here made "Next" look
/// like it randomly ended the sequence: it chains the next phase's duration off the
/// stale original boundary, so any real delay between the alert firing and the tap
/// (trivially reached with short phase durations) makes it walk through, or exhaust,
/// several phases in one call. `materializingPhase` (what `steppedToNextPhase` is built
/// on) always lands on exactly the next phase, timed from the moment of the tap.
///
/// `phaseIndex` is the global index (loopIndex * phases.count + phaseIndex) of the
/// phase whose alert carried this button. Needed since phases are pre-armed (see
/// `AlarmController.performSequenceReschedule`): after a Stop (not Next) on phase k
/// with the app never opened, phase k+1's pre-armed alert rings while the stored
/// payload still sits on phase k — "Next" there must start k+2, not k+1. -1 (the
/// default, also what alarms scheduled by 1.0.3 decode to) means "the stored phase".
/// A tap on an alert the stored payload has already moved past is a no-op beyond
/// refreshing the UI.
struct AdvanceSequenceIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Advance Sequence"
    /// Button-only (Live Activity, widget, alarm alert): hidden from Shortcuts and
    /// Spotlight, where it showed as a duplicate of the Siri intents with a raw
    /// "Timer ID" field. Buttons still run it, like the snippet's "Add a Minute"
    /// (also non-discoverable); AlarmKit's alert button is a device check (1.0.9).
    static let isDiscoverable = false

    @Parameter(title: "Timer ID") var timerID: String
    @Parameter(title: "Phase Index", default: -1) var phaseIndex: Int

    init() {
        self.timerID = ""
        self.phaseIndex = -1
    }
    init(timerID: String, phaseIndex: Int = -1) {
        self.timerID = timerID
        self.phaseIndex = phaseIndex
    }

    func perform() async throws -> some IntentResult {
        await LiveActivityActions.advanceSequence(timerID: timerID, phaseIndex: phaseIndex)
        return .result()
    }
}

struct EndSequenceIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "End Sequence"
    /// Button-only (Live Activity, widget, alarm alert): hidden from Shortcuts and
    /// Spotlight, where it showed as a duplicate of the Siri intents with a raw
    /// "Timer ID" field. Buttons still run it, like the snippet's "Add a Minute"
    /// (also non-discoverable); AlarmKit's alert button is a device check (1.0.9).
    static let isDiscoverable = false

    @Parameter(title: "Timer ID") var timerID: String

    init() { self.timerID = "" }
    init(timerID: String) { self.timerID = timerID }

    func perform() async throws -> some IntentResult {
        await LiveActivityActions.endSequence(timerID: timerID)
        return .result()
    }
}

/// Explicitly skip this anniversary, leaving the yearly series enabled.
struct AdvanceAnnualCountdownIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Next Anniversary"
    /// Button-only (Live Activity, widget, alarm alert): hidden from Shortcuts and
    /// Spotlight, where it showed as a duplicate of the Siri intents with a raw
    /// "Timer ID" field. Buttons still run it, like the snippet's "Add a Minute"
    /// (also non-discoverable); AlarmKit's alert button is a device check (1.0.9).
    static let isDiscoverable = false
    @Parameter(title: "Timer ID") var timerID: String
    @Parameter(title: "Occurrence End") var occurrenceEnd: Double
    init() { timerID = ""; occurrenceEnd = 0 }
    init(timerID: String, occurrenceEnd: Double) { self.timerID = timerID; self.occurrenceEnd = occurrenceEnd }
    func perform() async throws -> some IntentResult {
        await LiveActivityActions.advanceAnnual(timerID: timerID, occurrenceEnd: occurrenceEnd)
        return .result()
    }
}

/// The full-screen alert's second button for a timer shared with this phone as view
/// only: Next / Repeat / Next Year would change it for everyone, but AlarmKit needs a
/// second button to present the alert at all when the phone is unlocked. So it just
/// opens the app (harmless if the system doesn't open it).
struct OpenTimerAppIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Open Timer"
    /// Button-only (Live Activity, widget, alarm alert): hidden from Shortcuts and
    /// Spotlight, where it showed as a duplicate of the Siri intents with a raw
    /// "Timer ID" field. Buttons still run it, like the snippet's "Add a Minute"
    /// (also non-discoverable); AlarmKit's alert button is a device check (1.0.9).
    static let isDiscoverable = false
    static var openAppWhenRun = true

    /// Empty for alarms armed before 1.0.9 (then the alert is left to its Stop).
    @Parameter(title: "Timer ID", default: "") var timerID: String

    init() { timerID = "" }
    init(timerID: String) { self.timerID = timerID }

    func perform() async throws -> some IntentResult {
        await LiveActivityActions.dismissAlert(timerID: timerID)
        return .result()
    }
}
