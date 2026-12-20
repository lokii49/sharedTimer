//
//  TimerStore.swift
//  Shared
//

import Foundation
import WidgetKit

/// `save`/`delete` reload every widget timeline as a side effect (see `persist`). Widget
/// extension code must only ever call `loadAll` — writing from inside a timeline provider
/// would trigger a reload from within that same reload's render pass.
enum TimerStore {
    /// Optional process-local observer installed only by the main app. Enqueue work
    /// here; callbacks run under the write lock and must never read/write the store.
    static var didPersist: (() -> Void)?

    private static let appGroupID = "group.com.lokesh.sharedTimer"
    private static let key = "sharedTimers"
    private static let acknowledgedFinishKey = "sharedTimerAcknowledgedFinishIDs"
    private static let alarmKitArmedKey = "sharedTimerAlarmKitArmedIDs"
    private static let readOnlyKey = "sharedTimerReadOnlyIDs"
    private static let widgetFocusKey = "sharedTimerWidgetFocusID"

    /// One instance per process: the list used to build several of these per row per
    /// second. UserDefaults is thread-safe, and the suite still sees other processes'
    /// writes (the widget, Messages and the notification service write the same group).
    private static let defaults = UserDefaults(suiteName: appGroupID)

    /// True once any timer was ever saved on this install (the key stays, as `[]`, after
    /// every timer is deleted) — tells an update from a fresh install for What's New.
    static var hasStoredData: Bool {
        defaults?.object(forKey: key) != nil
    }

    private static let createdOutsideAppKey = "sharedTimersCreatedOutsideApp"
    /// The store was first written by the App Clip or the Messages extension, not the app
    /// (App Group data carries over when the full app is installed later). What's New
    /// reads "there is stored data" as "this is an update"; for such a store it isn't.
    static var wasCreatedOutsideApp: Bool {
        defaults?.bool(forKey: createdOutsideAppKey) ?? false
    }

    static func save(_ payload: TimerPayload) {
        save(contentsOf: [payload])
    }

    /// Several payloads in one locked read-modify-write, one encode and one widget
    /// reload — a CloudKit pull used to save each changed timer separately (a lock
    /// cycle, two decodes and a widget reload apiece).
    static func save(contentsOf payloads: [TimerPayload]) {
        guard !payloads.isEmpty else { return }
        withWriteLock {
            var (all, complete) = loadAllReportingCompleteness()
            for payload in payloads {
                let prior = all.first { $0.id == payload.id }
                all.removeAll { $0.id == payload.id }
                all.append(Self.keepingExtraTime(of: prior, in: payload))
                // Any prior "Stop" on this id was about the finish event it stopped — a
                // mutation that moves that finish (repeat, extend past finish, resume)
                // means a future finish should be free to alert again. A save that
                // leaves the finish where it was (a CloudKit echo of this device's own
                // Stop, a rename) must keep the Stop, or the app re-alerts on next open.
                // 1s absorbs the CloudKit Date round-trip.
                if stoppedEarly(from: prior, to: payload) {
                    noteStoppedEarly(payload)
                } else if finishMoved(from: prior, to: payload) {
                    clearAcknowledgedFinish(id: payload.id)
                }
                noteCelebrationRunEnded(prior: prior, saved: payload)
            }
            persist(all, storeWasComplete: complete)
        }
    }

    /// Saves `payload` only while the stored copy is still the one `prior` read (same
    /// stamp, same finish), checked under the write lock. For a peek (the notification
    /// service, Messages), whose `prior` was read before a pull that can take seconds:
    /// meanwhile the app's own pull or a tap may have stored something newer, which the
    /// peek's older copy overwrote (audit 2026-12-19, Y2). False when not saved.
    @discardableResult
    static func save(_ payload: TimerPayload, ifStillMatching prior: TimerPayload?) -> Bool {
        var saved = false
        withWriteLock {
            var (all, complete) = loadAllReportingCompleteness()
            let current = all.first { $0.id == payload.id }
            guard Self.unchangedSince(prior, current: current?.advancedSequence()) else { return }
            all.removeAll { $0.id == payload.id }
            all.append(Self.keepingExtraTime(of: current, in: payload))
            if stoppedEarly(from: current, to: payload) {
                noteStoppedEarly(payload)
            } else if finishMoved(from: current, to: payload) {
                clearAcknowledgedFinish(id: payload.id)
            }
            noteCelebrationRunEnded(prior: current, saved: payload)
            persist(all, storeWasComplete: complete)
            saved = true
        }
        return saved
    }

    /// Whether `current` is still the copy `prior` described: both missing, or the same
    /// stamp and finish.
    static func unchangedSince(_ prior: TimerPayload?, current: TimerPayload?) -> Bool {
        switch (prior, current) {
        case (nil, nil): return true
        case let (prior?, current?):
            let sameStamp: Bool = switch (prior.updatedAt, current.updatedAt) {
            case (nil, nil): true
            case let (a?, b?): abs(a.timeIntervalSince(b)) < 1
            default: false
            }
            return sameStamp && !finishMoved(from: prior, to: current)
        default: return false
        }
    }

    static func delete(id: String) {
        withWriteLock {
            var (all, complete) = loadAllReportingCompleteness()
            all.removeAll { $0.id == id }
            persist(all, storeWasComplete: complete)
            noteDeleted(id: id)
            clearAcknowledgedFinish(id: id)
            forgetCelebrationMoments(id: id)
            updateIDSet(alarmKitArmedKey, id: id, member: false)
            updateIDSet(readOnlyKey, id: id, member: false)
        }
    }

    /// When each timer was deleted (any process), so History can tell a timer
    /// deleted while still running from one that ended and was then deleted: the app,
    /// suspended meanwhile, sees only that it's gone.
    private static let deletedAtKey = "timerDeletedAt.v1"
    /// Kept as long as History keeps a run (90 days; History's last view of a timer is
    /// on disk, so an app unopened for days still scans a timer deleted mid-run), the
    /// newest 500.
    static let deletionMarkLifetime: TimeInterval = 90 * 86_400
    private static func noteDeleted(id: String, now: Date = Date()) {
        var marks = (defaults?.dictionary(forKey: deletedAtKey) as? [String: Double]) ?? [:]
        marks = marks.filter { now.timeIntervalSince1970 - $0.value < deletionMarkLifetime }
        marks[id] = now.timeIntervalSince1970
        if marks.count > 500 {
            marks = Dictionary(uniqueKeysWithValues: marks.sorted { $0.value > $1.value }.prefix(500).map { ($0.key, $0.value) })
        }
        defaults?.set(marks, forKey: deletedAtKey)
    }

    static func deletionTimes() -> [String: Date] {
        ((defaults?.dictionary(forKey: deletedAtKey) as? [String: Double]) ?? [:]).mapValues { Date(timeIntervalSince1970: $0) }
    }

    /// Every read-modify-write of this store runs under an exclusive `flock` on a
    /// lock file in the App Group container. The app, the Messages extension, the
    /// App Clip and in-app intents can all write concurrently (separate processes,
    /// or separate threads of one), and an unguarded load → mutate → persist let one
    /// writer silently drop another's change. Not re-entrant: helpers called from
    /// inside (`clearAcknowledgedFinish`, `updateIDSet`) never take it themselves.
    /// Falls back to running unlocked if the container is unavailable. Readers
    /// (`loadAll`, the widget) don't lock — each `set` of a key is atomic already.
    private static func withWriteLock(_ body: () -> Void) {
        guard let url = FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: appGroupID)?
            .appendingPathComponent("TimerStore.lock") else { return body() }
        let fd = open(url.path, O_CREAT | O_RDWR, 0o644)
        guard fd >= 0 else { return body() }
        defer { close(fd) }
        // A signal can interrupt the wait; retry rather than run unlocked.
        while flock(fd, LOCK_EX) != 0 && errno == EINTR {}
        defer { flock(fd, LOCK_UN) }
        body()
    }

    /// Adds/removes `id` in a string-set key. Caller holds the write lock.
    /// Drops ids of timers no longer stored from the acknowledged / AlarmKit-armed /
    /// view-only registries: only `delete` removed them, so every pruned timer left its
    /// id behind, and each check (some in the 1 s tick) scans the whole list. App
    /// foreground only, with a complete store (see the caller).
    static func pruneIDSets(keeping timerIDs: Set<String>) {
        withWriteLock {
            // Read again under the lock: a timer saved by another process after the
            // caller's read had its fresh flag dropped (audit C8).
            guard let stored = loadAllIfComplete() else { return }
            let timerIDs = timerIDs.union(stored.map(\.id))
            for key in [acknowledgedFinishKey, alarmKitArmedKey, readOnlyKey] {
                let ids = defaults?.stringArray(forKey: key) ?? []
                let kept = ids.filter { timerIDs.contains($0) }
                if kept.count != ids.count { defaults?.set(kept, forKey: key) }
            }
            let seen = defaults?.stringArray(forKey: seenMomentsKey) ?? []
            let keptSeen = seen.filter { timerIDs.contains(String($0.split(separator: "|").first ?? "")) }
            if keptSeen.count != seen.count { defaults?.set(keptSeen, forKey: seenMomentsKey) }
        }
    }

    private static func updateIDSet(_ key: String, id: String, member: Bool) {
        var ids = Set(defaults?.stringArray(forKey: key) ?? [])
        let changed = member ? ids.insert(id).inserted : ids.remove(id) != nil
        guard changed else { return }
        defaults?.set(Array(ids), forKey: key)
    }

    /// Ids with a current or upcoming sequence-phase alert armed through AlarmKit.
    /// Written only by `AlarmController` (main app — AlarmKit itself is unavailable in
    /// extensions); read by the Messages extension and App Clip, which can't see
    /// AlarmKit's own state. Opening a shared timer there must not arm a second
    /// notification + custom Live Activity on top of the main app's AlarmKit alarm
    /// (double alert, and the "too many Live Activities" bug). Plain App Group data, no
    /// AlarmKit import — this file still compiles into the Widget.
    static func setAlarmKitArmed(id: String, _ armed: Bool) {
        withWriteLock { updateIDSet(alarmKitArmedKey, id: id, member: armed) }
    }

    /// The timer the user last acted on from a widget / Live Activity button. An
    /// unconfigured Single Timer widget keeps showing it even once paused or finished,
    /// so Resume / Repeat stay on screen right where they tapped — otherwise the widget
    /// jumped to another timer, or to "No Timers", the moment they hit Pause.
    /// Written by the app (LiveActivityActions); read by the widget.
    /// It holds for `widgetFocusHolds` after the tap, then the widget picks the soonest
    /// timer again: before, one tap pinned an unconfigured widget to that timer for good
    /// (a countdown months out stayed over a 5-minute timer started later; ext F6).
    static func setWidgetFocus(id: String, at date: Date = Date()) {
        defaults?.set(id, forKey: widgetFocusKey)
        defaults?.set(date.timeIntervalSince1970, forKey: widgetFocusKey + ".at")
    }

    static let widgetFocusHolds: TimeInterval = 3600

    static var widgetFocusID: String? {
        focus(defaults?.string(forKey: widgetFocusKey),
              setAt: defaults?.object(forKey: widgetFocusKey + ".at") as? TimeInterval, now: Date())
    }

    /// The focus still in force at `now` (pure, tested). One stored before its time
    /// was (no `setAt`) has expired.
    static func focus(_ id: String?, setAt: TimeInterval?, now: Date) -> String? {
        guard let id, let setAt else { return nil }
        return now.timeIntervalSince1970 - setAt < widgetFocusHolds ? id : nil
    }

    static func isAlarmKitArmed(id: String) -> Bool {
        (defaults?.stringArray(forKey: alarmKitArmedKey) ?? []).contains(id)
    }

    /// Shared with this device as "view only" (the owner's choice in Manage Sharing,
    /// enforced by CloudKit's server). Every mutation entry point — app, Messages, Siri,
    /// Live Activity/widget buttons, Watch relay, notification actions — checks this and
    /// offers only silence/remove. In TimerStore, not CloudLink, so the widget (which
    /// can't see CloudLink) can hide its buttons too. Written by CloudSyncController.
    static func setReadOnly(id: String, _ readOnly: Bool) {
        guard isReadOnly(id: id) != readOnly else { return }
        withWriteLock { updateIDSet(readOnlyKey, id: id, member: readOnly) }
        // The widgets show or hide their buttons by this; they only re-read when told.
        WidgetCenter.shared.reloadAllTimelines()
    }

    static func isReadOnly(id: String) -> Bool {
        (defaults?.stringArray(forKey: readOnlyKey) ?? []).contains(id)
    }

    /// "Stop" tapped on the vibration-only finish notification (see AppDelegate's
    /// `UNUserNotificationCenterDelegate`) — there's nothing actively buzzing in the
    /// background to interrupt (`VibrationPlayer` is foreground-only), so "Stop" means
    /// "don't auto-buzz when the app is next opened/foregrounded for this finish."
    /// Checked by `AlarmController.shouldVibrateInApp`.
    static func acknowledgeFinish(id: String) {
        withWriteLock { updateIDSet(acknowledgedFinishKey, id: id, member: true) }
    }

    /// A Stop in Messages or the Clip: marks the finish stopped only while the stored
    /// copy, as of now, is still finished. A sequence phase or repeating countdown that
    /// just rang is already advanced, and the mark then silenced the *next* phase's
    /// in-app alert (deeper audit R2; the app's `InAppRinging.stopAcknowledges`).
    @discardableResult
    static func acknowledgeFinishIfStillFinished(id: String, at date: Date = Date()) -> Bool {
        var marked = false
        withWriteLock {
            guard let stored = loadAll().first(where: { $0.id == id })?.advancedSequence(at: date),
                  !stored.isPaused, stored.endDate <= date else { return }
            updateIDSet(acknowledgedFinishKey, id: id, member: true)
            marked = true
        }
        return marked
    }

    /// Whether the stored copy's run differs from the shown one as of `date` (end,
    /// pause, phase): a change made elsewhere the shown copy lags. Never the stamp or the
    /// label, so an echo of the same run still rings. Another process advancing the
    /// same phase reads the same. Pure (deeper audit R6).
    static func runMovedElsewhere(shown: TimerPayload, stored: TimerPayload, at date: Date = Date()) -> Bool {
        let a = stored.advancedSequence(at: date), b = shown.advancedSequence(at: date)
        return abs(a.endDate.timeIntervalSince(b.endDate)) >= 1 || a.isPaused != b.isPaused
            || abs((a.pausedRemaining ?? 0) - (b.pausedRemaining ?? 0)) >= 1
            || a.sequence?.phaseIndex != b.sequence?.phaseIndex || a.sequence?.loopIndex != b.sequence?.loopIndex
    }

    static func isFinishAcknowledged(id: String) -> Bool {
        (defaults?.stringArray(forKey: acknowledgedFinishKey) ?? []).contains(id)
    }

    // MARK: Celebration moments seen (1.0.16)

    /// The moments this phone has shown, as "id|end" (end in whole seconds). A one-off's
    /// finish has `acknowledgeFinish`, but a repeating celebration moves its finish on to
    /// next year at once, which clears that, so its moment on open (owner, 2026-12-19:
    /// "within the hour, like New Year") is kept per occurrence here.
    static let seenMomentsKey = "celebrationMomentsSeen.v1"

    /// The moment marked seen for this timer (one per timer), whatever its end: a
    /// repeating celebration's stored copy has moved on from it (re-audit, Undo).
    static func celebrationSeenEnd(id: String) -> Date? {
        (defaults?.stringArray(forKey: seenMomentsKey) ?? []).lazy
            .filter { $0.hasPrefix(id + "|") }
            .compactMap { Double($0.dropFirst(id.count + 1)) }
            .first.map { Date(timeIntervalSince1970: $0) }
    }

    static func markCelebrationSeen(id: String, end: Date) {
        withWriteLock {
            var seen = (defaults?.stringArray(forKey: seenMomentsKey) ?? []).filter { !$0.hasPrefix(id + "|") }
            seen.append("\(id)|\(Int(end.timeIntervalSince1970.rounded()))")
            defaults?.set(Array(seen.suffix(200)), forKey: seenMomentsKey)
        }
    }

    /// `after`: also seen when shown up to this long after `end`. A repeating
    /// celebration's moment found on open is the rule's time; extended or resumed, it was
    /// shown at its real, later end, and matched only within 60 s, it showed again
    /// (audit, celebrations #2).
    static func isCelebrationSeen(id: String, end: Date, after: TimeInterval = 0) -> Bool {
        (defaults?.stringArray(forKey: seenMomentsKey) ?? []).contains { entry in
            let parts = entry.split(separator: "|")
            guard parts.count == 2, parts[0] == Substring(id), let seconds = Double(parts[1]) else { return false }
            let offset = seconds - end.timeIntervalSince1970
            return offset > -60 && offset < max(60, after)
        }
    }

    /// A moment that waited (for a sheet to close) is still shown: within the hour of its
    /// end, not shown here meanwhile, and the timer still stored (audit, celebrations #4;
    /// the app and Messages).
    static func celebrationMomentStillDue(_ moment: TimerPayload, at date: Date = Date()) -> Bool {
        date.timeIntervalSince(moment.endDate) < TimerPayload.overtimeLimit
            // The window `unseenCelebrationMoment` uses: a repeating moment found at its
            // rule's time was seen at its real, later end (deeper audit).
            && !isCelebrationSeen(id: moment.id, end: moment.endDate,
                                  after: moment.recurrence == nil ? 0 : TimerPayload.overtimeLimit)
            && loadAll().contains(where: { $0.id == moment.id })
    }

    /// Caller holds the write lock.
    private static func forgetCelebrationMoments(id: String) {
        let seen = defaults?.stringArray(forKey: seenMomentsKey) ?? []
        let kept = seen.filter { !$0.hasPrefix(id + "|") }
        if kept.count != seen.count { defaults?.set(kept, forKey: seenMomentsKey) }
    }

    /// The end of a repeating celebration's run that the store has since moved on to its
    /// next occurrence (the rederive, any process): an extended run ended later than its
    /// rule's time, and once moved on only the rule's time was known, so the moment
    /// shown on opening said the rule's time (audit, celebrations caption). The last one
    /// per timer, for the hour a moment can still show. Caller holds the write lock.
    private static let celebrationRunEndsKey = "celebrationRunEnds.v1"
    /// Recorded as read on this phone's clock (a floating one's projected end), which is
    /// how `recentCelebrationMoment` compares it; a stored copy made in a zone west of
    /// here ended hours "after" the rule's time read here, and no moment showed.
    private static func noteCelebrationRunEnded(prior: TimerPayload?, saved: TimerPayload, now: Date = Date()) {
        guard let raw = prior, raw.celebration != nil, raw.recurrence != nil, !raw.isPaused else { return }
        let prior = raw.projectedCelebration()
        guard prior.endDate <= now, saved.projectedCelebration().endDate > prior.endDate.addingTimeInterval(1) else { return }
        var ends = (defaults?.dictionary(forKey: celebrationRunEndsKey) as? [String: Double]) ?? [:]
        ends = ends.filter { now.timeIntervalSince1970 - $0.value < TimerPayload.overtimeLimit }
        ends[prior.id] = prior.endDate.timeIntervalSince1970
        defaults?.set(ends, forKey: celebrationRunEndsKey)
    }

    static func celebrationRunEnd(id: String) -> Date? {
        ((defaults?.dictionary(forKey: celebrationRunEndsKey) as? [String: Double])?[id]).map { Date(timeIntervalSince1970: $0) }
    }

    /// The celebration moment to show for `payload` when it's opened at `date`: one that
    /// ended within the hour and not yet shown on this phone.
    static func unseenCelebrationMoment(_ payload: TimerPayload, at date: Date = Date(), timeZone: TimeZone = .current) -> TimerPayload? {
        guard let moment = payload.recentCelebrationMoment(at: date, timeZone: timeZone, runEnd: celebrationRunEnd(id: payload.id)),
              !isCelebrationSeen(id: moment.id, end: moment.endDate,
                                 after: moment.recurrence == nil ? 0 : TimerPayload.overtimeLimit) else { return nil }
        // A Stop doesn't count as seen, a one-off's included (owner's pick 2A,
        // 2026-12-20, reversing K14): Stop on the Lock Screen alarm silenced it while
        // nobody saw the moment. The moment marks itself seen when it shows; a stop made
        // on another phone is marked seen when it's stored (`noteStoppedEarly`).
        return moment
    }

    /// CloudKit records don't carry `extraTime`, so a pulled copy arrives with 0. When it
    /// describes the same run as the stored copy (same length and end — this device's
    /// own change echoing back), keep the stored extends so the ring
    /// doesn't jump back to full.
    static func keepingExtraTime(of stored: TimerPayload?, in payload: TimerPayload) -> TimerPayload {
        // A floating celebration's copies are compared as read on this clock.
        let prior = stored?.projectedCelebration()
        guard payload.extraTime == 0, let prior, prior.extraTime > 0, prior.duration == payload.duration,
              prior.isPaused == payload.isPaused else { return payload }
        let sameRun = payload.isPaused
            ? abs((prior.pausedRemaining ?? 0) - (payload.pausedRemaining ?? 0)) < 1
            : abs(prior.endDate.timeIntervalSince(payload.endDate)) < 1
        guard sameRun else { return payload }
        var copy = payload
        copy.extraTime = prior.extraTime
        return copy
    }

    /// Whether a reload should silence a foreground finish loop (Messages, Clip) that may
    /// be ringing for `shown`. A sequence phase or yearly occurrence that just ended is
    /// already advanced to the next one, so "not expired" doesn't mean the finish went
    /// away: only a moved finish, a pause or a Stop does (1.0.14 C5 #3).
    /// A change made in Messages moved the finish of a timer the app arms through
    /// AlarmKit, so Messages took the alert over (armed flag cleared, its own
    /// notification). iCloud refused the change and put back `reverted`: if that's the
    /// copy the app's alarm was armed for (`armedFor`, the finish unmoved), that alarm
    /// still covers it — the flag goes back and Messages' own alert goes, or both rang
    /// (1.0.14, a Messages audit item confirmed by reading).
    static func revertRestoresAlarmKitArmed(armedFor: TimerPayload?, reverted: TimerPayload) -> Bool {
        guard let armedFor else { return false }
        return !finishMoved(from: armedFor, to: reverted)
    }

    static func shouldStopFinishLoop(shown: TimerPayload, stored: TimerPayload, acknowledged: Bool) -> Bool {
        acknowledged || stored.isPaused || finishMoved(from: shown, to: stored)
    }

    /// Puts back a timer an Undo restores. `delete` cleared its Stop acknowledgment, and
    /// the save alone can't bring it back: a finish that was already stopped must not count
    /// overtime or alert again after Undo (1.0.14 C5 #8).
    static func restore(_ payload: TimerPayload, finishAcknowledged: Bool) {
        save(payload)
        if finishAcknowledged { acknowledgeFinish(id: payload.id) }
        // Not deleted after all: a later run leaving by the 24 h prune read as "deleted
        // before it ended", and History dropped it (re-audit, History #5b).
        withWriteLock {
            guard var marks = defaults?.dictionary(forKey: deletedAtKey) as? [String: Double],
                  marks.removeValue(forKey: payload.id) != nil else { return }
            defaults?.set(marks, forKey: deletedAtKey)
        }
    }

    static func finishMoved(from stored: TimerPayload?, to saved: TimerPayload) -> Bool {
        // A floating celebration read in another time zone hasn't moved its finish.
        guard let prior = stored?.projectedCelebration() else { return true }
        let payload = saved.projectedCelebration()
        return abs(prior.endDate.timeIntervalSince(payload.endDate)) >= 1 || prior.isPaused != payload.isPaused
    }

    /// Whether `saved` ends a run `prior` still had running: a Stop (✕, End Sequence,
    /// Cancel) here or on another phone, never a finish reached on its own (both copies
    /// end at the same time then). Pure.
    static func stoppedEarly(from prior: TimerPayload?, to saved: TimerPayload, at date: Date = Date()) -> Bool {
        guard let prior else { return false }
        let before = prior.advancedSequence(at: date), after = saved.advancedSequence(at: date)
        return !before.isPaused && before.endDate > date.addingTimeInterval(1)
            && !after.isPaused && after.endDate <= date
    }

    /// A run stopped early is stopped here too: a ✕ on another phone saved here as a
    /// finished copy rang the in-app alarm and opened the celebration's moment on every
    /// other phone, though nobody reached the end (deeper audit R1). Caller holds the
    /// write lock.
    private static func noteStoppedEarly(_ payload: TimerPayload) {
        updateIDSet(acknowledgedFinishKey, id: payload.id, member: true)
        if payload.celebration != nil {
            var seen = (defaults?.stringArray(forKey: seenMomentsKey) ?? []).filter { !$0.hasPrefix(payload.id + "|") }
            // As readers compute the moment: a floating one's end in this zone.
            let end = payload.projectedCelebration().endDate
            seen.append("\(payload.id)|\(Int(end.timeIntervalSince1970.rounded()))")
            defaults?.set(Array(seen.suffix(200)), forKey: seenMomentsKey)
        }
    }

    /// Caller holds the write lock.
    private static func clearAcknowledgedFinish(id: String) {
        updateIDSet(acknowledgedFinishKey, id: id, member: false)
    }

    static func loadAll() -> [TimerPayload] {
        loadAllReportingCompleteness().payloads
    }

    /// nil when some stored entry couldn't be decoded (a newer build's timer) — for a
    /// caller that must know it sees *every* timer, like AlarmController's stray sweep,
    /// to which a newer build's timer would otherwise look ownerless.
    static func loadAllIfComplete() -> [TimerPayload]? {
        let loaded = loadAllReportingCompleteness()
        return loaded.complete ? loaded.payloads : nil
    }

    /// `complete` is false when some stored entry couldn't be decoded (written by a
    /// newer version, say) — only then does `persist` need its second pass to carry
    /// those entries over.
    private static func loadAllReportingCompleteness() -> (payloads: [TimerPayload], complete: Bool) {
        guard let data = defaults?.data(forKey: key) else { return ([], true) }
        // Whole-array decode first: cheap, and covers every payload written by this
        // build. Falls back to decoding entry-by-entry only if that fails, so one
        // payload a future schema change can't parse drops just itself instead of
        // wiping every timer in the store.
        if let decoded = try? JSONDecoder().decode([TimerPayload].self, from: data) {
            return (decoded, true)
        }
        // Cast to [Any] first, not [[String: Any]] directly — a wrong-typed element
        // (not even an object) would fail that cast for the whole array and fall
        // straight back to the wipe this function exists to avoid.
        guard let rawArray = try? JSONSerialization.jsonObject(with: data) as? [Any] else {
            return ([], false)
        }
        let decoder = JSONDecoder()
        let payloads = rawArray.compactMap { entry -> TimerPayload? in
            guard let dict = entry as? [String: Any],
                  let entryData = try? JSONSerialization.data(withJSONObject: dict) else { return nil }
            return try? decoder.decode(TimerPayload.self, from: entryData)
        }
        return (payloads, false)
    }

    private static func undecodableEntries(excluding ids: Set<String>) -> [Any] {
        guard let data = defaults?.data(forKey: key),
              (try? JSONDecoder().decode([TimerPayload].self, from: data)) == nil,
              let rawArray = try? JSONSerialization.jsonObject(with: data) as? [Any] else { return [] }
        let decoder = JSONDecoder()
        return rawArray.filter { entry in
            guard let dict = entry as? [String: Any] else { return false }
            if let id = dict["id"] as? String, ids.contains(id) { return false }
            guard let entryData = try? JSONSerialization.data(withJSONObject: dict) else { return false }
            return (try? decoder.decode(TimerPayload.self, from: entryData)) == nil
        }
    }

    private static func persist(_ payloads: [TimerPayload], storeWasComplete: Bool) {
        let cutoff = Date().addingTimeInterval(-86400)
        // A sequence-owning payload's raw `endDate` is only the CURRENT phase's — a
        // multi-day sequence not foregrounded in 24h+ would otherwise look
        // long-expired here even though later phases haven't run yet. Project it
        // forward first (pure/idempotent, doesn't mutate what's actually stored) so
        // the prune decision reflects whether the whole sequence is really done.
        let trimmed = payloads.filter {
            let projected = $0.advancedSequence()
            return projected.isPaused || projected.endDate > cutoff
        }
        guard var data = try? JSONEncoder().encode(trimmed) else { return }
        // Entries this build can't decode (written by a newer version, say) were left out
        // of `payloads` by loadAll; writing without them deleted those timers for good.
        // Carry them over untouched, unless a decodable payload now has the same id.
        let undecodable = storeWasComplete ? [] : undecodableEntries(excluding: Set(trimmed.map(\.id)))
        if !undecodable.isEmpty,
           let encoded = try? JSONSerialization.jsonObject(with: data) as? [Any],
           let merged = try? JSONSerialization.data(withJSONObject: encoded + undecodable) {
            data = merged
        }
        if defaults?.object(forKey: key) == nil, Bundle.main.bundleIdentifier != "com.lokesh.sharedTimer" {
            defaults?.set(true, forKey: createdOutsideAppKey)
        }
        defaults?.set(data, forKey: key)
        // The home-screen widget only re-reads the App Group store when told to — otherwise
        // it keeps showing its last timeline entry until whatever refresh date it computed
        // last, which for a far-out countdown can be hours away.
        WidgetCenter.shared.reloadAllTimelines()
        didPersist?()
    }
}
