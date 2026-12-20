//
//  WatchSyncController.swift
//  sharedTimer
//
//  iPhone <-> Watch sync via WatchConnectivity — see CLAUDE.md's Phase 3 (watch) plan.
//  App Groups do NOT sync across physical devices (iPhone and Watch have separate
//  container filesystems, even though "paired") — verified against Apple's own guidance
//  before writing this, not assumed. CloudKit alone was also rejected: most timers are
//  never shared, so they never get a CloudLink and never reach CloudKit at all (see
//  CloudSyncController.swift's own documented behavior) — a CloudKit-only watch app would
//  show nothing for someone who's never shared a timer.
//
//  So the watch is a thin mirror of this device's full local TimerStore, kept in sync via
//  WCSession's application context (replaces-not-queues, delivered on the watch's next
//  wake). Mutations initiated on the watch relay back here as a message and are applied
//  through the exact same TimerStore/NotificationScheduler/LiveActivityController/
//  CloudSyncController sequence every other surface uses — the watch never touches any of
//  those directly (ActivityKit isn't even available on watchOS).
//
//  Same invariant as CloudSyncController.swift: push is an explicit, separate call at
//  each mutation call site (ContentView.apply()/delete()/pullCloudChanges(),
//  AppDelegate's push handler), never folded into TimerStore.save() itself — TimerStore
//  is shared into the Widget target, which must never gain a network/IPC side effect from
//  a timeline-provider render pass.
//
//  Main app target only — the watch has no companion process of its own to run a second
//  WCSession from, so a mutation made in the Messages extension or via a Siri intent while
//  this app is fully backgrounded won't reach the watch until this app is next
//  foregrounded. Same shape as the existing CloudKit-push limitation already documented
//  for the Messages extension.
//

import AppIntents
import Foundation
import WatchConnectivity

enum WatchSyncController {
    private static let session = WCSession.default
    private static let delegate = SessionDelegate()

    static func activate() {
        guard WCSession.isSupported() else { return }
        session.delegate = delegate
        session.activate()
    }

    /// Fire-and-forget snapshot push — call after every local TimerStore change.
    /// updateApplicationContext replaces any pending context rather than queuing, so a
    /// burst of calls collapses to the latest state.
    static func pushCurrentState() {
        guard WCSession.isSupported(), session.activationState == .activated,
              session.isPaired, session.isWatchAppInstalled else { return }
        let snapshot = watchSnapshot(TimerStore.loadAll())
        guard let data = fittedContext(snapshot) else { return }
        do {
            // Left out only for size: the watch keeps its copy instead of saying
            // "Removed on iPhone" (deeper audit, accepted-risk round).
            try session.updateApplicationContext(["timers": data, "omitted": omittedIDs(snapshot, fitted: data)])
        } catch {
            log("pushCurrentState failed: \(error)")
        }
    }

    /// What the watch can actually show. Its model has no sequence, schedule or
    /// recurrence awareness, so each payload is projected to its current phase /
    /// occurrence first (a raw stored phase read as finished mid-sequence), a still
    /// pending sequence is left out (it would count down wait + phase 0 as one timer),
    /// and only the fields the watch decodes are sent — the full sequence envelope can
    /// be 64 KiB per timer, and an oversized context fails every push.
    static func watchSnapshot(_ payloads: [TimerPayload], at date: Date = Date()) -> [WatchTimer] {
        payloads.map { $0.advancedSequence(at: date) }
            .filter { !$0.isPending(at: date) }
            .map(WatchTimer.init)
    }

    /// WatchConnectivity refuses an application context past a limit it doesn't publish
    /// (`payloadTooLarge`), and a refused context leaves the watch on its last one for
    /// good. Kept well under the 64 KB usually quoted.
    static let contextBudget = 48_000

    /// The snapshot encoded within `contextBudget`: past it, finished timers go first
    /// (longest finished first), then the ones that could ring furthest away (a paused
    /// one counts at its time left). Labels are cut to 200 characters (the watch shows
    /// one line).
    static func fittedContext(_ timers: [WatchTimer], at date: Date = Date(), budget: Int = contextBudget) -> Data? {
        let encoder = JSONEncoder()
        var trimmed = timers.map { $0.trimmedLabel(200) }
        if let whole = try? encoder.encode(trimmed), whole.count <= budget { return whole }
        // What comes next goes before any whole timer: first cut to one ahead, then none.
        for keep in [1, 0] {
            trimmed = trimmed.map { timer in
                var timer = timer
                if let next = timer.next { timer.next = keep == 0 ? nil : Array(next.prefix(keep)) }
                return timer
            }
            if let whole = try? encoder.encode(trimmed), whole.count <= budget { return whole }
        }
        // Smaller goes first: by how soon it could ring (a paused one at its time left,
        // the earliest it could), finished last (the longest finished last of all).
        func rank(_ t: WatchTimer) -> (Int, TimeInterval) {
            if t.pausedRemaining == nil, t.endDate <= date { return (1, -t.endDate.timeIntervalSince1970) }
            return (0, t.pausedRemaining ?? t.endDate.timeIntervalSince(date))
        }
        // Each sized once: "[" + items joined by "," + "]".
        var kept: [WatchTimer] = []
        var size = 2
        for timer in trimmed.sorted(by: { rank($0) < rank($1) }) {
            guard let item = try? encoder.encode(timer) else { continue }
            let added = item.count + (kept.isEmpty ? 0 : 1)
            guard size + added <= budget else { break }
            kept.append(timer)
            size += added
        }
        // Original order for the ones kept (the watch sorts on its own).
        let keptIDs = Set(kept.map(\.id))
        return try? encoder.encode(trimmed.filter { keptIDs.contains($0.id) })
    }

    /// The snapshot's timers the fitted context left out. Pure.
    static func omittedIDs(_ timers: [WatchTimer], fitted data: Data) -> [String] {
        struct ID: Decodable { let id: String }
        let kept = Set(((try? JSONDecoder().decode([ID].self, from: data)) ?? []).map(\.id))
        return timers.map(\.id).filter { !kept.contains($0) }
    }

    /// The watch's `TimerPayload` coding keys, nothing else (WatchShared/TimerModel.swift).
    struct WatchTimer: Encodable {
        let id: String
        var label: String
        let endDate: Date
        let duration: TimeInterval
        let pausedRemaining: TimeInterval?
        let extraTime: TimeInterval
        let readOnly: Bool
        let repeats: Bool
        let kind: TimerKind
        let alarmEnabled: Bool
        let vibrationEnabled: Bool
        /// The next phases or occurrences (WatchShared's `TimerPayload.Next`), so the
        /// watch moves on at each end without the phone app running. Omitted when none.
        var next: [Next]?

        struct Next: Encodable, Equatable {
            var label: String
            let endDate: Date
            let duration: TimeInterval
            let kind: TimerKind
        }

        /// How many are sent: a phase or occurrence ahead is ~120 bytes. As many as the
        /// phone arms ahead (`AlarmController.sequenceWindow`): with 4, a watch left
        /// alone showed a sequence finished while its phases still rang.
        static let nextLimit = 8

        func trimmedLabel(_ limit: Int) -> WatchTimer {
            var copy = self
            if label.count > limit { copy.label = String(label.prefix(limit)) }
            copy.next = next?.map { run in
                var run = run
                if run.label.count > limit { run.label = String(run.label.prefix(limit)) }
                return run
            }
            return copy
        }

        init(_ payload: TimerPayload) {
            id = payload.id; label = payload.label; endDate = payload.endDate
            duration = payload.duration; pausedRemaining = payload.pausedRemaining; extraTime = payload.extraTime; readOnly = TimerStore.isReadOnly(id: payload.id)
            repeats = payload.recurrence != nil
            kind = payload.kind; alarmEnabled = payload.alarmEnabled; vibrationEnabled = payload.vibrationEnabled
            let upcoming = Self.upcoming(after: payload)
            next = upcoming.isEmpty ? nil : upcoming
        }

        /// A running sequence's next phases, or a repeating countdown's next occurrences,
        /// as `advancedSequence` will reach them. Pure.
        static func upcoming(after payload: TimerPayload, limit: Int = nextLimit) -> [Next] {
            guard !payload.isPaused else { return [] }
            if payload.sequence != nil {
                return payload.upcomingSequencePhases(limit: limit + 1).dropFirst().map {
                    Next(label: $0.phase.label, endDate: $0.endDate, duration: $0.phase.duration, kind: $0.phase.kind)
                }
            }
            guard let rule = payload.recurrence else { return [] }
            var runs: [Next] = []
            var end = payload.endDate
            while runs.count < limit, let following = rule.nextDate(after: end.addingTimeInterval(1)), following > end {
                runs.append(Next(label: payload.label, endDate: following, duration: following.timeIntervalSince(end), kind: payload.kind))
                end = following
            }
            return runs
        }
    }

    private class SessionDelegate: NSObject, WCSessionDelegate {
        func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
            if let error {
                log("activation failed: \(error)")
            } else if state == .activated {
                // Delegate callbacks arrive on a background queue; keep store reads on main
                // like the message handler below.
                DispatchQueue.main.async { pushCurrentState() }
            }
        }

        func sessionDidBecomeInactive(_ session: WCSession) {}
        /// A Watch was paired or the Watch app installed/removed while this app runs:
        /// send the current timers now instead of waiting for the next change or
        /// foreground (`pushCurrentState` checks `isWatchAppInstalled` itself).
        func sessionWatchStateDidChange(_ session: WCSession) {
            DispatchQueue.main.async { pushCurrentState() }
        }
        func sessionDidDeactivate(_ session: WCSession) { session.activate() }

        /// A mutation relayed from the watch. Applied independently of ContentView — same
        /// pattern AppDelegate's silent-push handler already uses — through the exact
        /// same static calls every other surface uses, so it schedules
        /// notifications/Live Activity/CloudKit push identically. A foregrounded
        /// ContentView/TimerDetailView picks up the result through the
        /// `.externalTimerStoreChange` post below.
        func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
            // WCSessionDelegate callbacks land on a background queue — every other
            // async-callback path here hops to main before touching TimerStore/
            // NotificationScheduler/LiveActivityController (see ContentView.
            // pullCloudChanges, MessagesViewController.acceptShareIfNeeded); this one
            // needs the same hop, not least because LiveActivityController.start's
            // Activity.request and TimerStore.persist's WidgetCenter.reloadAllTimelines
            // both assume it.
            DispatchQueue.main.async {
                // A rejected command says so (`ok: false`) and re-sends the real state:
                // the watch applied it optimistically and otherwise kept showing it.
                func reject() {
                    pushCurrentState()
                    replyHandler(["ok": false])
                }
                guard let id = message["id"] as? String, let op = message["op"] as? String else {
                    reject(); return
                }
                // A Repeat on the alert while Timer was closed: the run it started (G3).
                AlarmController.foldPanelRepeats(ids: [id])
                let all = TimerStore.loadAll()
                guard let existing = all.first(where: { $0.id == id })?.advancedSequence() else { reject(); return }
                // The watch has no pending-state awareness at all (its TimerModel copy
                // doesn't even carry scheduledStartDate) -- it would show Pause/+1:00
                // for a still-pending timer with no way to know that's meaningless.
                // Guard it here, on the phone side, same as the main app's own row/
                // detail controls already do.
                guard !existing.isPending() else { reject(); return }
                // Same rejection as Siri's `.timerFinished`: pausing a finished timer
                // froze it at 0s, and a paused sequence never advances again.
                guard !existing.isFinished else { reject(); return }
                // Shared with this phone as view only: the owner alone can change it.
                guard !TimerStore.isReadOnly(id: id) else { reject(); return }
                // A sequence phase or yearly occurrence the watch wasn't showing (it moved
                // on while the tap travelled): the change landed on the next one (audit
                // C9). Rejected, and the watch gets the real state. Older watch builds
                // send no end.
                if let shown = message["end"] as? Double,
                   !WatchCommandCheck.matchesShownOccurrence(existing, shownEnd: Date(timeIntervalSince1970: shown)) {
                    reject(); return
                }
                let action: String
                let updated: TimerPayload
                switch op {
                case "pause": updated = existing.paused(); action = "paused"
                case "resume": updated = existing.resumed(); action = "resumed"
                case "extend": updated = existing.extended(by: 60); action = "extended"
                case "shorten":
                    // The phone's rule decides (never to the end, never a repeat).
                    guard let shorter = existing.shortened(by: 60) else { reject(); return }
                    updated = shorter; action = "shortened"
                default: reject(); return
                }
                // Pause on an already-paused timer (a stale watch view) is a no-op —
                // don't save or push a CloudKit write that changes nothing.
                if (op == "pause" && existing.isPaused) || (op == "resume" && !existing.isPaused) {
                    pushCurrentState()
                    replyHandler(["ok": true])
                    return
                }
                TimerStore.save(updated)
                let push = CloudSyncController.reservePush(updated, action: action)
                // Same arming sequence as ContentView.armAlerts: AlarmKit alarm when
                // either toggle is on (either kind), local notification only when both
                // are off, custom Live Activity only for that both-off case (AlarmKit
                // runs its own whenever it owns the alert).
                // Awaited: a watch message can wake a suspended app, and iOS may
                // suspend it again before a fire-and-forget reschedule reaches
                // AlarmKit — same rule as the intents and the push handler.
                Task { @MainActor in
                    // Shown at once, before the arming: an open detail screen kept the old
                    // copy for those seconds, and a Pause tapped there dropped this change
                    // (audit, Watch #1; the rule LiveActivityActions follows).
                    NotificationCenter.default.post(name: .externalTimerStoreChange, object: nil)
                    pushCurrentState()
                    // A person's change on the watch: end an earlier occurrence still ringing.
                    await AlarmController.dismissRinging(timerID: updated.id, reason: "change")
                    // The newest stored copy: two commands close together each armed the
                    // one they made, so a Pause landing after a Resume could win.
                    // Deleted meanwhile: nothing to arm (re-arming re-created an alarm the delete
                    // had just cleared; re-audit, Watch #5).
                    await TimerArming.armIfStillStored(id: updated.id)
                    // Answered only once armed: the pending reply is what keeps a woken
                    // app running until AlarmKit has the change.
                    replyHandler(["ok": true])
                    TimerShortcuts.updateAppShortcutParameters()
                    await push.send()
                }
            }
        }
    }

    private static func log(_ message: String) {
        print("WatchSync: \(message)")
    }
}

/// Posted whenever a mutation lands on this device from outside ContentView's own
/// apply()/delete() calls (watch relay here; AppDelegate's CloudKit silent-push handler
/// too) — ContentView's `timers` is a local @State array with no other way to learn
/// TimerStore changed while the app is already foregrounded (scenePhase only fires on
/// background<->active transitions, not while staying active).
extension Notification.Name {
    static let externalTimerStoreChange = Notification.Name("externalTimerStoreChange")
}

enum WatchCommandCheck {
    /// False when a sequence or repeating countdown is now on a different occurrence than
    /// the one whose end the watch showed. Plain timers always match (an extend made
    /// elsewhere is still the same timer).
    static func matchesShownOccurrence(_ current: TimerPayload, shownEnd: Date) -> Bool {
        guard current.sequence != nil || current.recurrence != nil, !current.isPaused else { return true }
        return abs(current.endDate.timeIntervalSince(shownEnd)) < 1
    }
}
