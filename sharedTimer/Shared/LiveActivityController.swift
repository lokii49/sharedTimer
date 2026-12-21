//
//  LiveActivityController.swift
//  Shared
//

import ActivityKit
import Foundation

enum LiveActivityController {
    static func start(for payload: TimerPayload) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        // A Live Activity's no-update budget is ~8h (see `refreshAll` below) -- starting
        // one for a payload that may not even begin running for days would just die
        // long before the timer does. `armAlerts` still schedules the real alert
        // (AlarmKit/notification) immediately regardless -- only this cosmetic surface
        // waits. Once the start time passes, the next `armAlerts` call (foregrounding,
        // or any other mutation) starts it normally.
        // N8: within `scheduleWindow` of its start, a scheduled card is requested ahead
        // instead, so it appears on time with Timer closed.
        guard !payload.isPending() else { return schedule(payload) }

        // An ended activity can linger (dismissal pending) — updating it does nothing,
        // so only reuse one that's still active.
        if let existing = activeActivity(for: payload.id) {
            // A card still waiting for an old start (Start Now, or one that didn't go
            // live by itself) is replaced by a live one, never left waiting.
            if existing.activityState == .pending {
                Task {
                    await existing.end(nil, dismissalPolicy: .immediate)
                    await requestUnlessReplaced(payload)
                }
                return
            }
            Task { await existing.update(content(for: payload)) }
            return
        }
        guard shouldRequest(payload), CardMemory.mayRequest(payload) else { return }
        request(payload)
    }

    /// Never *request* a new card for a timer that's already over: a pulled or echoed
    /// Stop/Cancel (both toggles off) reaches `TimerArming.arm`, which would otherwise
    /// pop up a fresh "Finished" card for a timer the person just stopped. Projected
    /// through `advancedSequence` first, because an un-advanced mid-sequence payload
    /// also reads `isFinished` (`remaining <= 0`) while the sequence is still running.
    /// An existing active card is still updated (above), so it can show Finished.
    static func shouldRequest(_ payload: TimerPayload, at date: Date = Date()) -> Bool {
        !payload.advancedSequence(at: date).isFinished
    }

    /// `start`, awaited — for an intent's `perform()`, which the system may tear down
    /// as soon as it returns (same rule as `AlarmController.rescheduleAwaiting`).
    static func startAwaiting(for payload: TimerPayload) async {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        guard !payload.isPending() else { return await scheduleAwaiting(payload) }
        if let existing = activeActivity(for: payload.id) {
            if existing.activityState == .pending {
                await existing.end(nil, dismissalPolicy: .immediate)
                await requestUnlessReplaced(payload)
                return
            }
            await existing.update(content(for: payload))
            return
        }
        guard shouldRequest(payload), CardMemory.mayRequest(payload) else { return }
        // Awaited: an intent's process may end as soon as it returns, and the old card's
        // end left in a bare Task could be cut off (audit 2026-12-19, AL9).
        await endLingering(payload.id)
        request(payload)
    }

    /// After ending a waiting (`.pending`) card: two starts in a row (Start Now, then
    /// the tick's on-time start a second later) both saw it waiting, both ended it and
    /// both requested — two live cards. The second finds the first's card and updates it.
    /// Not for a timer deleted while its waiting card was being ended (Start Now, then a
    /// quick Delete): its `end(id:)` ran before this request, which left a running card
    /// for a timer no longer there (alerts F12).
    private static func requestUnlessReplaced(_ payload: TimerPayload) async {
        guard stillStored(payload.id) else { return }
        if let live = activeActivity(for: payload.id), live.activityState != .pending {
            await live.update(content(for: payload))
        } else if shouldRequest(payload) {
            await endLingering(payload.id)
            request(payload)
        }
    }

    /// A finished card of this timer lingers ended for 5 min (`endFinished`) and isn't
    /// reusable (`activeActivity`): a Repeat in that window showed both the old
    /// "Finished" card and the new running one. Taken down before a request.
    private static func endLingering(_ id: String) async {
        for old in Activity<TimerActivityAttributes>.activities where old.attributes.timerID == id && old.activityState == .ended {
            await old.end(nil, dismissalPolicy: .immediate)
        }
    }

    /// Whether the timer is still in the store (the app, Messages and the Clip all save
    /// before arming). Swappable for tests.
    nonisolated(unsafe) static var stillStored: (String) -> Bool = { id in TimerStore.loadAll().contains { $0.id == id } }

    private static func activeActivity(for id: String) -> Activity<TimerActivityAttributes>? {
        // `.stale` too: every running card is stale once its `staleDate` (the end) passes,
        // and is still on screen — requesting a new one then left two cards for one timer
        // (a quiet sequence past phase 0, a widget Repeat after a finish). `.pending` too:
        // a card scheduled ahead (N8) is the one to keep once its start arrives.
        Activity<TimerActivityAttributes>.activities.first {
            $0.attributes.timerID == id && ($0.activityState == .active || $0.activityState == .stale || $0.activityState == .pending)
        }
    }

    /// How far ahead a scheduled sequence's card is requested. A Live Activity lasts
    /// about 8 h without updates and it isn't confirmed whether that counts from the
    /// request or the start, so only starts within this window are scheduled; a later
    /// one is scheduled when the app next arms it inside the window (foreground, edit).
    static let scheduleWindow: TimeInterval = 7 * 3600

    /// Whether `payload` should get a card scheduled ahead now (pure, tested).
    static func shouldSchedule(_ payload: TimerPayload, at date: Date = Date()) -> Bool {
        guard payload.isPending(at: date), let start = payload.scheduledStartDate else { return false }
        return start.timeIntervalSince(date) <= scheduleWindow
    }

    /// N8 (owner's pick A, 2026-11-28): a scheduled card with the quiet banner iOS
    /// requires for it — a silent sound (iOS has no "no sound" case, as for AlarmKit).
    /// Only reached for payloads with no AlarmKit alert (callers arm the custom card
    /// only then). Reuses a card already scheduled or showing.
    private static func schedule(_ payload: TimerPayload) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled, shouldSchedule(payload),
              let start = payload.scheduledStartDate else { return }
        if let existing = activeActivity(for: payload.id) {
            Task { await existing.update(content(for: payload)) }
            return
        }
        requestScheduled(payload, start: start)
    }

    /// `schedule`, awaited: the intent path's update of a waiting card was a bare Task
    /// an ending process could cut off (cross-check AL9). The request itself stays
    /// synchronous, as in `schedule`, so two calls can't both request one.
    private static func scheduleAwaiting(_ payload: TimerPayload) async {
        guard ActivityAuthorizationInfo().areActivitiesEnabled, shouldSchedule(payload),
              let start = payload.scheduledStartDate else { return }
        if let existing = activeActivity(for: payload.id) {
            await existing.update(content(for: payload))
            return
        }
        requestScheduled(payload, start: start)
    }

    private static func requestScheduled(_ payload: TimerPayload, start: Date) {
        let label = TimerPayload.clampedLabel(payload.label, maxBytes: 256)
        let attributes = TimerActivityAttributes(timerID: payload.id, label: label, kind: payload.kind)
        let alert = AlertConfiguration(title: LocalizedStringResource("\(label) started"),
                                       body: LocalizedStringResource("\(TimeFormat.display(payload.duration))"),
                                       sound: .named("vibration_silent.caf"))
        do {
            _ = try Activity.request(attributes: attributes, content: content(for: payload), pushType: nil,
                                     style: .standard, alertConfiguration: alert, start: start)
            // Remembered like a live request: swiped away once live, a phase change
            // requested it again (alarms audit #7).
            CardMemory.noteRequested(payload)
        } catch {
            print("SharedTimer scheduled live activity error: \(error)")
        }
    }

    private static func request(_ payload: TimerPayload) {
        // Labels capped by bytes: ActivityKit rejects content over 4 KB, and a plain
        // timer's label (unlike a link's or a phase's) is otherwise unbounded.
        let attributes = TimerActivityAttributes(timerID: payload.id, label: TimerPayload.clampedLabel(payload.label, maxBytes: 256), kind: payload.kind)
        // A lingering finished card goes first (`endLingering`; `start` awaits it, the
        // other callers end it here without waiting).
        for old in Activity<TimerActivityAttributes>.activities where old.attributes.timerID == payload.id && old.activityState == .ended {
            Task { await old.end(nil, dismissalPolicy: .immediate) }
        }
        do {
            _ = try Activity.request(attributes: attributes, content: content(for: payload))
            CardMemory.noteRequested(payload)
        } catch {
            print("SharedTimer live activity start error: \(error)")
        }
    }

    static func update(for payload: TimerPayload) {
        Task {
            for activity in Activity<TimerActivityAttributes>.activities where activity.attributes.timerID == payload.id {
                await activity.update(content(for: payload))
            }
        }
    }

    /// `end`, awaited — see `startAwaiting`.
    static func endAwaiting(id: String) async {
        for activity in Activity<TimerActivityAttributes>.activities where activity.attributes.timerID == id {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    /// `update`, awaited — for an intent or background task that may be suspended once
    /// it returns.
    static func updateAwaiting(for payload: TimerPayload) async {
        for activity in Activity<TimerActivityAttributes>.activities where activity.attributes.timerID == payload.id {
            await activity.update(content(for: payload))
        }
    }

    static func end(id: String) {
        Task {
            for activity in Activity<TimerActivityAttributes>.activities where activity.attributes.timerID == id {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    /// Ends the Live Activity of every finished payload: its final state lingers on
    /// the Lock Screen for a few minutes (so a glance still shows "Finished"), then
    /// the system removes it. Called when the app sees a finish — the live zero
    /// crossing and on every launch/foreground — since nothing can run at the finish
    /// moment itself while the app is closed (the staleDate covers that gap).
    static func endFinished(_ payloads: [TimerPayload]) {
        for payload in payloads where payload.isFinished && !payload.isPaused {
            let dismissal = max(Date(), payload.endDate).addingTimeInterval(5 * 60)
            Task {
                for activity in Activity<TimerActivityAttributes>.activities where activity.attributes.timerID == payload.id {
                    await activity.end(content(for: payload), dismissalPolicy: .after(dismissal))
                }
            }
        }
    }

    /// Re-pushes every running timer's still-live Activity, resetting its no-update
    /// budget (iOS ends an activity roughly 8h after its last push) before a long
    /// countdown's Live Activity ages out. Deliberately calls `update`, not `start`:
    /// "no matching activity" is indistinguishable here from "the system aged it out"
    /// vs. "the person swiped it away on the Lock Screen" — recreating in the second
    /// case would make a dismissed Live Activity reappear on every foreground. Call
    /// opportunistically (e.g. app foregrounding) — there's no server here to push
    /// this on a schedule while the app isn't running.
    static func refreshAll(from payloads: [TimerPayload]) {
        for payload in payloads where !payload.isPaused && !payload.isFinished {
            update(for: payload)
        }
    }

    private static func content(for payload: TimerPayload) -> ActivityContent<TimerActivityAttributes.ContentState> {
        ActivityContent(
            state: TimerActivityAttributes.ContentState(
                endDate: payload.endDate, pausedRemaining: payload.pausedRemaining,
                label: TimerPayload.clampedLabel(payload.label, maxBytes: 256), kind: payload.kind, upcoming: upcomingQuietPhases(of: payload),
                noOvertime: payload.sequence != nil || payload.recurrence != nil ? true : nil,
                span: payload.span, celebration: payload.celebration != nil ? true : nil),
            // Stale at the finish moment: when the app isn't running to end it, the
            // system still re-renders the card as stale, and TimerLiveActivityWidget
            // shows "Finished" (no buttons) instead of a frozen 0:00 for hours. For a
            // sequence that same re-render switches to the next phase in `upcoming`.
            staleDate: payload.isPaused ? nil : payload.endDate,
            relevanceScore: relevanceScore(for: payload)
        )
    }

    /// Which of this app's cards the Dynamic Island shows and how the Lock Screen
    /// orders them when several run at once: the running timer that finishes soonest
    /// first, then any other running timer, then paused ones (least time left first),
    /// then a lingering Finished card. Derived from the finish *time*, not the time
    /// left, so cards updated at different moments still compare correctly without
    /// re-scoring every card. Bands, in whole minutes (ActivityKit documents no range;
    /// only the order matters, and it stores the value as a Double — read back exact on
    /// device): running = 2e9 − minutes since 1970 of the finish (always above 1e9 until
    /// the year 3870), paused = 1e9 − minutes left (1…1e9−1), Finished 0. Only this app's
    /// custom card — AlarmKit's own Live Activity takes no score.
    /// Every custom card scores below zero. AlarmKit's own card (an alarm timer) takes
    /// no score of ours — it sits at the default — and a positive quiet score put the quiet
    /// timer in the island over a ringing-soon alarm timer (seen on the 14 Pro,
    /// 2026-11-27: 10-minute quiet card shown, 2-minute alarm card hidden). Shifted down,
    /// alarm cards lead and quiet cards keep their order among themselves.
    static let belowAlarmKit: Double = 3_000_000_000

    static func relevanceScore(for payload: TimerPayload, at date: Date = Date()) -> Double {
        let current = payload.advancedSequence(at: date)
        if let remaining = current.pausedRemaining {
            return 1_000_000_000 - min(max(1, (remaining / 60).rounded(.up)), 999_999_999) - Self.belowAlarmKit
        }
        guard current.endDate > date else { return -Self.belowAlarmKit }
        let finishMinute = (current.endDate.timeIntervalSince1970 / 60).rounded(.up)
        return 2_000_000_000 - min(max(0, finishMinute), 999_999_999) - Self.belowAlarmKit
    }

    /// Whether a sequence phase with either toggle on shows AlarmKit's own Live
    /// Activity instead of this card. The app installs its AlarmKit answer (false once
    /// AlarmKit is denied: this card is then the only one); false in Messages, which
    /// never reaches AlarmKit and starts no card for a timer the app armed there.
    nonisolated(unsafe) static var ringingPhasesHaveAlarmKitCard: () -> Bool = { false }

    /// The run of phases right after the current one that this card shows. A phase
    /// with either toggle on gets AlarmKit's own Live Activity when AlarmKit runs, so
    /// the list then stops there (past it the card reads Finished and AlarmKit's takes
    /// over); without AlarmKit every phase stays on this card (alerts F7).
    /// Capped at 4 with short labels: ActivityKit content must stay under 4 KB, and a
    /// wire label can be 512 bytes.
    static func upcomingQuietPhases(of payload: TimerPayload, ringingHaveAlarmKitCard: Bool = ringingPhasesHaveAlarmKitCard()) -> [TimerActivityAttributes.Phase]? {
        guard payload.sequence != nil else { return nil }
        let quiet = payload.upcomingSequencePhases(limit: 5).dropFirst()
            .prefix { !ringingHaveAlarmKitCard || (!$0.phase.alarmEnabled && !$0.phase.vibrationEnabled) }
        return quiet.map { TimerActivityAttributes.Phase(label: TimerPayload.clampedLabel($0.phase.label, maxBytes: 120), kind: $0.phase.kind, endDate: $0.endDate) }
    }
}

/// Which run of a timer last got a custom card, so a card the person swiped away isn't
/// requested again for the same run: every foreground re-armed quiet repeating
/// countdowns, and every launch every quiet timer, and each brought it back (audit
/// 2026-12-19, AL4). A new run (Repeat, Resume, Extend, the next occurrence) may get
/// one; so may the same run 8 hours on, when iOS has ended the first card itself.
enum CardMemory {
    static var defaults = UserDefaults(suiteName: "group.com.lokesh.sharedTimer")
    private static let key = "liveCardRequested.v1"
    static let systemLifetime: TimeInterval = 8 * 3600

    /// The run a card shows: a sequence's whole run (its final end), a paused timer's
    /// time left, otherwise the end.
    static func runKey(_ payload: TimerPayload, at date: Date = Date()) -> String {
        if let left = payload.pausedRemaining { return "p\(Int(left.rounded()))" }
        if let sequence = payload.sequence {
            let total = sequence.phases.count * sequence.loopCount
            let last = payload.upcomingSequencePhases(limit: max(1, total)).last?.endDate ?? payload.endDate
            return "s\(Int(last.timeIntervalSince1970.rounded()))"
        }
        return "e\(Int(payload.endDate.timeIntervalSince1970.rounded()))"
    }

    static func mayRequest(_ payload: TimerPayload, at date: Date = Date()) -> Bool {
        guard let entry = (defaults?.dictionary(forKey: key) as? [String: [String: Any]])?[payload.id],
              entry["run"] as? String == runKey(payload, at: date),
              let at = entry["at"] as? Double else { return true }
        return date.timeIntervalSince1970 - at >= systemLifetime
    }

    /// The app ended the card itself (AlarmKit took the alert over for a phase): a later
    /// quiet phase of the same run may have one again. Only a card the person swiped
    /// away stays away (alarms audit #2).
    static func forget(id: String) {
        var all = (defaults?.dictionary(forKey: key) as? [String: [String: Any]]) ?? [:]
        guard all.removeValue(forKey: id) != nil else { return }
        defaults?.set(all, forKey: key)
    }

    static func noteRequested(_ payload: TimerPayload, at date: Date = Date()) {
        var all = (defaults?.dictionary(forKey: key) as? [String: [String: Any]]) ?? [:]
        all = all.filter { (($0.value["at"] as? Double) ?? 0) > date.timeIntervalSince1970 - 7 * 86400 }
        all[payload.id] = ["run": runKey(payload, at: date), "at": date.timeIntervalSince1970]
        defaults?.set(all, forKey: key)
    }
}
