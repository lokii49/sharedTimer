import AppIntents
import Foundation

/// Pure state checks are separate from side effects so Siri's stale selections,
/// scheduled starts and background sequence catch-up can be tested without alarms.
enum TimerIntentActions {
    enum Mutation {
        case pause, resume, extend(minutes: Double), shorten(minutes: Double)

        var action: String {
            switch self {
            case .pause: return "paused"
            case .resume: return "resumed"
            case .extend: return "extended"
            case .shorten: return "shortened"
            }
        }
    }

    enum Status { case scheduled, running, paused, finished }

    struct Snapshot {
        let payload: TimerPayload
        let seconds: Double
        let status: Status
    }

    static func snapshot(_ stored: TimerPayload?, at date: Date = Date()) throws -> Snapshot {
        guard let stored else { throw TimerIntentError.timerNotFound }
        let payload = stored.advancedSequence(at: date)
        let exhausted = payload.sequence.map { $0.loopIndex >= $0.loopCount } ?? false
        let seconds = exhausted ? 0 : max(0, payload.pausedRemaining ?? payload.endDate.timeIntervalSince(date))
        let status: Status = seconds <= 0 ? .finished : payload.isPending(at: date) ? .scheduled
            : payload.isPaused ? .paused : .running
        return Snapshot(payload: payload, seconds: seconds, status: status)
    }

    static func updated(_ stored: TimerPayload?, mutation: Mutation, at date: Date = Date()) throws -> TimerPayload {
        // Validate before doing arithmetic: infinity / NaN must never get saved or
        // passed to AlarmKit, and minutes * 60 can overflow even for a finite input.
        switch mutation {
        case .extend(let minutes), .shorten(let minutes):
            guard minutes.isFinite, minutes > 0, (minutes * 60).isFinite else {
                throw TimerIntentError.nonPositiveMinutes
            }
        default: break
        }
        let current = try snapshot(stored, at: date)
        guard current.status != .scheduled else { throw TimerIntentError.timerScheduled }
        guard current.status != .finished else { throw TimerIntentError.timerFinished }
        switch mutation {
        case .pause: return current.payload.paused(at: date)
        case .resume: return current.payload.resumed(at: date)
        case .extend(let minutes):
            let interval = minutes * 60
            let end = (current.payload.pausedRemaining ?? current.payload.endDate.timeIntervalSinceReferenceDate) + interval
            guard end.isFinite else { throw TimerIntentError.nonPositiveMinutes }
            var updated = current.payload.extended(by: interval)
            updated.updatedAt = date
            return updated
        case .shorten(let minutes):
            // The phone's own rule (`canShorten`): never a repeating countdown (it would
            // ring twice), never to or past the end.
            guard current.payload.recurrence == nil else { throw TimerIntentError.repeatingCountdown }
            guard var updated = current.payload.shortened(by: minutes * 60, at: date) else { throw TimerIntentError.notEnoughTimeLeft }
            updated.updatedAt = date
            return updated
        }
    }

    static func read(timerID: String) throws -> Snapshot {
        // A Repeat on the alert while Timer was closed: the run it started (G3).
        AlarmController.foldPanelRepeats(ids: [timerID])
        return try snapshot(TimerStore.loadAll().first { $0.id == timerID })
    }

    static func perform(timerID: String, mutation: Mutation) async throws -> TimerPayload {
        try await performChange(timerID: timerID, mutation: mutation).payload
    }

    /// As `perform`, also saying whether anything changed: Pause on a paused timer
    /// (Resume on a running one) changes nothing, and must not offer an undo that would
    /// do the opposite (audit 2026-12-19, C4).
    static func performChange(timerID: String, mutation: Mutation) async throws -> (payload: TimerPayload, changed: Bool) {
        // Use the ID only: a saved Shortcut's entity name/state can be days old.
        // A Repeat on the alert while Timer was closed: the run it started (G3).
        AlarmController.foldPanelRepeats(ids: [timerID])
        let stored = TimerStore.loadAll().first { $0.id == timerID }
        guard !TimerStore.isReadOnly(id: timerID) else { throw TimerIntentError.timerReadOnly }
        let updated = try updated(stored, mutation: mutation)
        if case .pause = mutation, stored?.isPaused == true { return (updated, false) }
        if case .resume = mutation, stored?.isPaused == false { return (updated, false) }
        TimerStore.save(updated)
        // Reserved with the save, sent after arming (S1, see `reservePush`).
        let push = CloudSyncController.reservePush(updated, action: mutation.action)
        defer { push.open() }
        // Shown at once, before the arming (audit, Watch #1): an open detail screen kept
        // the old copy meanwhile, and a Pause tapped there dropped this change.
        await MainActor.run { NotificationCenter.default.post(name: .externalTimerStoreChange, object: nil) }
        WatchSyncController.pushCurrentState()
        // A person's change (Siri / Shortcuts): end an earlier occurrence still ringing.
        await AlarmController.dismissRinging(timerID: updated.id, reason: "change")
        // The newest stored copy, so two changes close together arm the later one.
        // Deleted meanwhile: nothing to arm (re-arming re-created an alarm the delete
        // had just cleared; re-audit, Watch #5).
        await TimerArming.armIfStillStored(id: updated.id)
        await MainActor.run { TimerShortcuts.updateAppShortcutParameters() }
        // iCloud before Spotlight: the people sharing it matter more than search,
        // and Spotlight's wait can run to its timeout.
        await push.send()
        await TimerSpotlightIndex.shared.refreshAwaiting()
        return (updated, true)
    }

    /// Whether an undo can reverse `mutation` on `payload`: Remove Time refuses a
    /// repeating countdown, so undoing Add Time on one did nothing (C7).
    static func canUndo(_ mutation: Mutation, on payload: TimerPayload) -> Bool {
        if case .extend = mutation { return payload.recurrence == nil }
        return true
    }

    static func spokenTime(_ seconds: Double) -> String {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.day, .hour, .minute, .second]
        formatter.unitsStyle = .full
        formatter.zeroFormattingBehavior = .dropAll
        return formatter.string(from: ceil(max(0, seconds))) ?? "0 seconds"
    }
}
