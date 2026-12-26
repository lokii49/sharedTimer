//
//  NotificationScheduler.swift
//  Shared
//

import Foundation
import UserNotifications
import os

enum NotificationScheduler {
    /// Category for a vibration-only finish notification (alarm off, vibration on) —
    /// gives it lock-screen "Repeat"/"Stop" actions, the closest available parity with
    /// AlarmKit's panel for a payload AlarmKit never touches. Registered + handled in
    /// the main app's AppDelegate only (same target scope AlarmKit itself has); setting
    /// it in every target that compiles this is harmless — an unregistered category just renders with
    /// no action buttons, so Messages/Clip notifications degrade silently.
    static let vibrationFinishCategoryID = "SHAREDTIMER_VIBRATION_FINISH"
    /// The same finish with Stop only: a sequence phase before the run's last, or an
    /// occurrence of a repeating countdown. Repeat restarts only a finished run, so on
    /// those it did nothing (alerts F11).
    static let vibrationFinishStopOnlyCategoryID = "SHAREDTIMER_VIBRATION_FINISH_STOP"

    /// Whether the finish of occurrence `index` (nil for a plain timer) ends the run, so
    /// Repeat on its notification can restart it.
    static func finishEndsRun(_ payload: TimerPayload, occurrence index: Int?) -> Bool {
        guard payload.recurrence == nil else { return false }
        guard let sequence = payload.sequence else { return true }
        guard let index else { return false }
        return index == sequence.phases.count * sequence.loopCount - 1
    }
    /// Someone asked to join the owner's per-person share (ShareInvites): Let Them View /
    /// Let Them Change / Don't Allow, handled by the app.
    static let accessRequestCategoryID = "SHAREDTIMER_ACCESS_REQUEST"

    /// "Rita asked to join." under the timer's name. Filled by the app (after a pull) or
    /// by the notification service (rewriting CloudKit's change alert).
    static func fillAccessRequest(_ content: UNMutableNotificationContent, label: String, name: String?, timerID: String, requesterID: String) {
        content.title = label.isEmpty ? String(localized: "Timer") : label
        content.body = name.map { String(localized: "\($0) asked to join.") } ?? String(localized: "Someone asked to join.")
        content.categoryIdentifier = accessRequestCategoryID
        content.userInfo["timerID"] = timerID
        content.userInfo["requesterID"] = requesterID
        content.threadIdentifier = timerID
        // Not a shared-timer update: a Focus muting those mustn't swallow a request that
        // is announced only once (the app's own request alerts are untagged too).
        content.filterCriteria = nil
    }
    /// N10 Focus filter: `filterCriteria` on the notifications a Focus may mute
    /// (`TimerFocusFilter`). Untagged ones — finish alerts — always come through.
    static let headsUpCriteria = "headsUp"
    static let sharedUpdateCriteria = "sharedUpdate"

    /// Posted (main queue) whenever a schedule attempt finds notification permission
    /// denied, so a foreground surface can tell the person their backgrounded timers
    /// won't alert them — `requestAuthorization`'s `granted == false` case used to be
    /// swallowed silently here.
    static let permissionDeniedNotification = Notification.Name("SharedTimerNotificationPermissionDenied")

    /// Posts `permissionDeniedNotification` at most once per process — `scheduleAlert`
    /// runs once per active timer on every launch, and without this a screen full of
    /// timers would fire the same alert N times.
    private static var hasReportedDenial = false

    static let sequenceWindow = 8
    private static let schedulingLock = NSLock()
    private static var generations: [String: UUID] = [:]

    /// `completion` runs once the requests were handed to the notification center (or
    /// nothing was scheduled) — on any thread.
    static func scheduleAlert(for payload: TimerPayload, excludingSequenceIndices: Set<Int> = [], excludingAnnualDates: Set<Date> = [],
                              completion: @escaping @Sendable () -> Void = {}) {
        cancel(id: payload.id)
        guard !payload.isPaused, !requests(for: payload, excludingSequenceIndices: excludingSequenceIndices, excludingAnnualDates: excludingAnnualDates).isEmpty else { return completion() }
        let generation = UUID()
        schedulingLock.lock()
        generations[payload.id] = generation
        schedulingLock.unlock()
        let center = UNUserNotificationCenter.current()
        // Check the *existing* status first: requestAuthorization's granted == false
        // covers both "already denied" and "just tapped Don't Allow on the prompt this
        // instant" — only the former should surface our own alert. Firing it the moment
        // someone answers the system prompt reads as arguing with their answer.
        center.getNotificationSettings { settings in
            if settings.authorizationStatus == .denied {
                reportDenialOnce()
                return completion()
            }
            // Not asked yet: the callback waits for the person's answer to the prompt, so
            // an awaiting caller (an intent, the push handler, background refresh, the
            // timer's serializer) must not wait on it — complete now, schedule on Allow.
            var finish: @Sendable () -> Void = completion
            if settings.authorizationStatus == .notDetermined {
                completion()
                finish = {}
            }
            let done = finish
            center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
                guard granted else { return done() }
                schedule(payload, generation: generation, excludingSequenceIndices: excludingSequenceIndices, excludingAnnualDates: excludingAnnualDates,
                         center: center, completion: done)
            }
        }
    }

    /// For the `*Awaiting` arming paths (intents, the push handler, background refresh):
    /// the old request is cancelled synchronously, so returning before the new one is
    /// added could let the process be suspended with neither scheduled.
    static func scheduleAlertAwaiting(for payload: TimerPayload, excludingSequenceIndices: Set<Int> = [], excludingAnnualDates: Set<Date> = []) async {
        await withCheckedContinuation { continuation in
            scheduleAlert(for: payload, excludingSequenceIndices: excludingSequenceIndices, excludingAnnualDates: excludingAnnualDates) {
                continuation.resume()
            }
        }
    }

    private static func reportDenialOnce() {
        guard !hasReportedDenial else { return }
        hasReportedDenial = true
        print("SharedTimer notification permission denied — timers won't alert in the background")
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: permissionDeniedNotification, object: nil)
        }
    }

    static func requestIDs(id: String) -> [String] {
        [id] + (0..<sequenceWindow).map { "\(id).phase.\($0)" } + [runOutWarningID(id: id)]
    }

    /// A long sequence's "only one alarm left" warning (`AlarmController`): one per
    /// timer, cancelled with its other notifications.
    static func runOutWarningID(id: String) -> String { "\(id).runout" }

    static func cancel(id: String) {
        schedulingLock.lock()
        defer { schedulingLock.unlock() }
        generations.removeValue(forKey: id)
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: requestIDs(id: id))
    }

    /// Drops a timer's heads-up reminders (`<id>.reminder.<kind>`). Only the main app
    /// plans them (TimerReminders), but Messages and the notification service also
    /// delete, pause or move timers — before this, those reminders still fired ("5 min
    /// left" for a deleted timer). Prefix match, so this file needn't know the kinds;
    /// the main app re-plans on its next foreground.
    static func cancelReminders(id: String) {
        let prefix = "\(id).reminder."
        let center = UNUserNotificationCenter.current()
        center.getPendingNotificationRequests { requests in
            let ids = requests.map(\.identifier).filter { $0.hasPrefix(prefix) }
            if !ids.isEmpty { center.removePendingNotificationRequests(withIdentifiers: ids) }
        }
    }

    /// On a finish notification whose occurrence wanted a loud alert: "alarm" or "vibrate"
    /// (absent for a quiet one, and on anything an older build scheduled). The app in
    /// front reads it to sound a finish that fell back from AlarmKit (AppDelegate
    /// `willPresent`).
    static let finishLoudnessKey = "finishLoudness"

    /// Fixed slots keep cancellation bounded even when the current phase changes.
    /// These requests work in Messages/Clip and as the main app's AlarmKit fallback.
    static func requests(for payload: TimerPayload, at date: Date = Date(), excludingSequenceIndices: Set<Int> = [], excludingAnnualDates: Set<Date> = []) -> [UNNotificationRequest] {
        let current = payload.advancedSequence(at: date)
        guard !current.isPaused else { return [] }
        let phases: [(SequencePhase, Date, Int?)]
        if let recurrence = current.recurrence {
            phases = current.upcomingAnnualDates(limit: min(recurrence.frequency.armedAhead, sequenceWindow), at: date).map {
                (SequencePhase(label: current.label, kind: .countdown, duration: current.duration,
                               alarmEnabled: current.alarmEnabled, vibrationEnabled: current.vibrationEnabled), $0, recurrence.year(of: $0))
            }
        } else if current.sequence != nil {
            phases = current.upcomingSequencePhases(limit: sequenceWindow).map { ($0.phase, $0.endDate, $0.globalIndex) }
        } else {
            phases = [(SequencePhase(label: current.label, kind: current.kind, duration: current.duration,
                                     alarmEnabled: current.alarmEnabled, vibrationEnabled: current.vibrationEnabled), current.endDate, nil)]
        }
        return phases.enumerated().compactMap { slot, occurrence in
            let (phase, end, index) = occurrence
            if current.recurrence != nil && excludingAnnualDates.contains(end) { return nil }
            if current.sequence != nil, let index, excludingSequenceIndices.contains(index) { return nil }
            let remaining = end.timeIntervalSince(date)
            guard remaining > 0 else { return nil }
            let content = UNMutableNotificationContent()
            content.title = phase.label
            content.body = current.recurrence?.frequency == .yearly ? String(localized: "Anniversary reached!") : current.recurrence != nil ? String(localized: "Countdown complete!") : index == nil ? (phase.kind == .countdown ? String(localized: "Countdown complete!") : String(localized: "Timer finished!")) : String(localized: "Sequence phase finished!")
            // A celebration's message is the banner, loud fallback included (it said
            // "Countdown complete!" when the alarm was on and AlarmKit wasn't allowed).
            if let celebration = current.celebration {
                let line = ([celebration.message] + [celebration.emoji.joined(separator: " ")]).filter { !$0.isEmpty }.joined(separator: " ")
                if !line.isEmpty { content.body = line }
            }
            content.userInfo["timerID"] = current.id
            if let index { content.userInfo[current.recurrence != nil ? "annualYear" : "sequenceGlobalIndex"] = index }
            if phase.alarmEnabled || phase.vibrationEnabled {
                content.userInfo[finishLoudnessKey] = phase.alarmEnabled ? "alarm" : "vibrate"
            }
            if phase.alarmEnabled {
                content.sound = UNNotificationSound(named: UNNotificationSoundName(AlarmTone.selected.fileName))
            } else if phase.vibrationEnabled {
                // iOS only plays a notification's haptic alongside a sound — `nil` gave a
                // silent, buzz-less banner. A digitally silent tone (bundled in every
                // target that schedules these) keeps the buzz without an audible tone.
                content.sound = UNNotificationSound(named: UNNotificationSoundName("vibration_silent.caf"))
                content.categoryIdentifier = finishEndsRun(current, occurrence: index) ? vibrationFinishCategoryID : vibrationFinishStopOnlyCategoryID
            } else if current.celebration != nil {
                // A celebration ends with a notification and the person's tone, nothing
                // full screen (owner's P3).
                content.sound = UNNotificationSound(named: UNNotificationSoundName(AlarmTone.selected.fileName))
            } else {
                content.sound = .default
            }
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, remaining), repeats: false)
            let identifier = index == nil ? current.id : "\(current.id).phase.\(slot)"
            return UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)
        }
    }

    /// iOS keeps 64 pending requests per app and drops the OLDEST added past that, not
    /// the latest to fire (iPhone 14 Pro, iOS 27.2, 2026-12-17: a 5-minute timer added
    /// before nine quiet daily repeats lost its notification). So beyond its first two,
    /// a timer's later occurrences or phases go in only while the app's total stays at
    /// `pendingBudget`, keeping room for timers started later.
    static let pendingBudget = 48

    /// How many of a timer's `wanted` requests to add when `others` are pending.
    static func budgetedCount(wanted: Int, others: Int) -> Int {
        guard wanted > 2 else { return wanted }
        return max(2, min(wanted, pendingBudget - others))
    }

    private static func schedule(_ payload: TimerPayload, generation: UUID, excludingSequenceIndices: Set<Int>, excludingAnnualDates: Set<Date>,
                                 center: UNUserNotificationCenter, completion: @escaping @Sendable () -> Void) {
        let wanted = requests(for: payload, excludingSequenceIndices: excludingSequenceIndices, excludingAnnualDates: excludingAnnualDates)
        guard !wanted.isEmpty else {
            return add(wanted, payload: payload, generation: generation, center: center, completion: completion)
        }
        // Every timer takes the turn, even one adding only one or two: added outside it,
        // they landed between another timer's count and its adds, and together went past
        // 64 (cross-check of AL2).
        // One timer at a time: timers armed together (launch, foreground) all read the
        // same pending count and together went past 64, and iOS dropped the oldest
        // (AL2, seen on the 14 Pro: 80 wanted, one timer lost its next alert). The next
        // reads the count only after this one's requests were added.
        let asked = Date()
        budgetQueue.async {
            let held = takeBudgetTurn()
            answeredOnce(within: 10, ask: { done in center.getPendingNotificationRequests { done($0.map(\.identifier)) } }) { existing in
                let ownIDs = Set(requestIDs(id: payload.id))
                let others = existing.filter { !ownIDs.contains($0) }.count
                let timed = retimed(wanted, waited: Date().timeIntervalSince(asked))
                add(Array(timed.prefix(budgetedCount(wanted: timed.count, others: others))),
                    payload: payload, generation: generation, center: center) {
                    if held { budgetTurn.signal() }
                    completion()
                }
            }
        }
    }

    /// How many of a timer's heads-up reminders to add when `others` are pending: the
    /// earliest always, the rest only within `pendingBudget`. Pure.
    static func reminderBudgetedCount(wanted: Int, others: Int) -> Int {
        max(min(wanted, 1), min(wanted, pendingBudget - others))
    }

    /// Heads-up reminders (`TimerReminders`) take the same turn and budget as finish
    /// alerts: added outside them, they pushed the total past 64 and iOS dropped the
    /// oldest added — possibly a finish alert (cross-check X3). `wanted` is in fire
    /// order. `add` runs on the turn and calls back when its adds are in.
    static func addReminders(_ wanted: [UNNotificationRequest], timerID: String,
                             pendingIDs: @escaping (@escaping ([String]) -> Void) -> Void = { done in
                                 UNUserNotificationCenter.current().getPendingNotificationRequests { done($0.map(\.identifier)) } },
                             add: @escaping ([UNNotificationRequest], @escaping () -> Void) -> Void,
                             completion: @escaping @Sendable () -> Void = {}) {
        guard !wanted.isEmpty else { return completion() }
        let asked = Date()
        budgetQueue.async {
            let held = takeBudgetTurn()
            answeredOnce(within: 10, ask: pendingIDs) { existing in
                let own = "\(timerID).reminder."
                let others = existing.filter { !$0.hasPrefix(own) }.count
                let timed = retimed(wanted, waited: Date().timeIntervalSince(asked))
                add(Array(timed.prefix(reminderBudgetedCount(wanted: timed.count, others: others)))) {
                    if held { budgetTurn.signal() }
                    completion()
                }
            }
        }
    }

    /// Requests whose time-interval triggers were counted from before they waited their
    /// turn, moved earlier by that wait: a trigger counts from when it's added, so each
    /// fired late by its time in the queue (alarms audit #5). One already due fires in
    /// 1 s. Calendar triggers are absolute and stay as they are. Pure.
    static func retimed(_ requests: [UNNotificationRequest], waited: TimeInterval) -> [UNNotificationRequest] {
        guard waited >= 0.5 else { return requests }
        return requests.map { request in
            guard let trigger = request.trigger as? UNTimeIntervalNotificationTrigger, !trigger.repeats else { return request }
            let interval = max(1, trigger.timeInterval - waited)
            return UNNotificationRequest(identifier: request.identifier, content: request.content,
                                         trigger: UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false))
        }
    }

    /// The pending ids, or none after `within` seconds: a read that never answered kept
    /// the turn and its caller waiting for good (alarms audit #5). Answers once.
    static func answeredOnce(within seconds: TimeInterval, ask: (@escaping ([String]) -> Void) -> Void,
                             answer: @escaping ([String]) -> Void) {
        let once = OSAllocatedUnfairLock(initialState: false)
        let reply: ([String]) -> Void = { ids in
            guard once.withLock({ done in defer { done = true }; return !done }) else { return }
            answer(ids)
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { reply([]) }
        ask(reply)
    }

    private static let budgetQueue = DispatchQueue(label: "com.lokesh.sharedTimer.notificationBudget")
    private static let budgetTurn = DispatchSemaphore(value: 1)

    /// Waits for the turn, at most 10 s: a pending-list read that never answered would
    /// otherwise hold every later alert in this process. Past that it goes ahead without
    /// the turn (and gives back nothing it didn't take).
    private static func takeBudgetTurn() -> Bool {
        budgetTurn.wait(timeout: .now() + 10) == .success
    }

    private static func add(_ pending: [UNNotificationRequest], payload: TimerPayload, generation: UUID,
                            center: UNUserNotificationCenter, completion: @escaping @Sendable () -> Void) {
        schedulingLock.lock()
        guard generations[payload.id] == generation else {
            schedulingLock.unlock()
            return completion()
        }
        let group = DispatchGroup()
        for request in pending {
            group.enter()
            center.add(request) { _ in group.leave() }
        }
        schedulingLock.unlock()
        group.notify(queue: .global(qos: .userInitiated), execute: completion)
    }
}
