//
//  CloudLink.swift
//  Shared
//
//  Maps a local `TimerPayload.id` to the CloudKit record/zone it's backed by, when that
//  timer is cloud-synced. Deliberately NOT a field on `TimerPayload` — the payload's
//  `.url()`/`.from(url:)` wire format (App Clip, docs/t.html, plain iMessage links) must
//  stay small and unchanged, so cloud identity lives in its own local-only table instead.
//
//  A timer with no entry here is purely local — pre-CloudKit timers, or ones that were
//  never shared, or ones whose share creation failed and fell back to a plain link. That
//  absence is a normal, handled state everywhere this is read (see CloudSyncController),
//  the same way `TimerPayload`'s own tolerant decode treats a missing `kind` as `.timer`.
//
//  Lives in Shared/, compiled by sharedTimer and sharedTimerMessages only (target
//  membership exceptions in the project — see CLAUDE.md). Not present in sharedTimerClip or sharedTimerWidget: neither target
//  ever resolves a timer's cloud identity.
//

import Foundation

/// Where a single timer's CloudKit record lives, and whether this device owns it.
struct CloudLink: Codable {
    /// == TimerPayload.id.
    let timerID: String
    /// CKRecord.ID.recordName of the Timer record (same string as `timerID` by
    /// construction — kept as its own field so the CloudKit-facing code never assumes
    /// that equality holds, in case a future record type needs a different name).
    let recordName: String
    /// The custom zone's name ("SharedTimers").
    let zoneName: String
    /// The zone's owner: "__defaultOwner__" when this device owns the timer, or the
    /// sharer's opaque CKRecordZone.ID.ownerName when this device is a participant
    /// reading from its own sharedCloudDatabase.
    let zoneOwnerName: String
    /// True if this device created the timer (writes go to privateCloudDatabase and this
    /// device may delete the record for everyone). False if this device accepted a share
    /// (writes go to sharedCloudDatabase; deleting only removes the local copy — see
    /// CloudSyncController.pushDelete).
    let isOwner: Bool
    /// The CKShare's own record name, owner side only — lets the owner re-derive
    /// `share.url` later (e.g. to reshare) without a network round trip. Participants
    /// don't need this, since they only ever look up the Timer record itself.
    let shareRecordName: String?

    /// Shared with other people: a participant always, an owner once a CKShare exists.
    /// Since 1.0.7 an owner link can exist without a share — a timer synced between
    /// this person's own devices (CloudSyncController.syncOwnTimers) — and that isn't
    /// "shared": plain Delete, no Manage Sharing, no permission badge.
    var isShared: Bool { !isOwner || shareRecordName != nil }
}

/// Local-only store for every timer's `CloudLink`, keyed by `timerID`. Same App Group
/// suite `TimerStore` uses, different key — this table is never synced itself, only
/// consulted to know WHERE to sync a given timer.
enum CloudLinkStore {
    private static let appGroupID = "group.com.lokesh.sharedTimer"
    private static let key = "cloudLinks"

    /// One instance per process: the list used to build several of these per row per
    /// second. UserDefaults is thread-safe, and the suite still sees other processes'
    /// writes (the widget, Messages and the notification service write the same group).
    private static let defaults = UserDefaults(suiteName: appGroupID)

    static func get(timerID: String) -> CloudLink? {
        all()[timerID]
    }

    static func set(_ link: CloudLink) {
        lock.withLock {
            var links = all()
            links[link.timerID] = link
            persist(links)
        }
        // The record is this timer's again: a queued removal of it as a stray upload
        // would delete the live timer on every device (cross-check of Y5).
        if link.isOwner { removePendingDelete(timerID: strayUploadPrefix + link.timerID) }
    }

    /// `pendingDeletes` key prefix for an upload queued for removal (not a timer's id).
    static let strayUploadPrefix = "stray-upload:"


    /// Read-modify-write of one existing link under the lock — `transform` sees the
    /// current stored value, so a concurrent `set`/`remove` isn't overwritten with a
    /// copy captured earlier (CloudKit callbacks run concurrently). No-op if absent.
    static func update(timerID: String, _ transform: (CloudLink) -> CloudLink) {
        lock.withLock {
            var links = all()
            guard let link = links[timerID] else { return }
            links[timerID] = transform(link)
            persist(links)
        }
    }

    /// Serializes read-modify-writes of the links dictionary, across processes.
    private static let lock = AppGroupLock("CloudLinks")

    static func remove(timerID: String) {
        lock.withLock {
            var links = all()
            links.removeValue(forKey: timerID)
            persist(links)
        }
        setShareURL(nil, timerID: timerID)
        setShareViewOnly(false, timerID: timerID)
        TimerStore.setReadOnly(id: timerID, false)
        ShareInviteMemoryStore.remove(timerID)
        setPushOwed(timerID: timerID, action: nil)
    }

    // MARK: - Share URL cache

    private static let shareURLKey = "cloudShareURLs"
    private static let shareViewOnlyKey = "cloudShareViewOnly"

    /// The CKShare URL last seen for a timer, so re-sharing doesn't wait on CloudKit.
    /// A share's URL is stable for its lifetime; `createShare` refreshes this whenever it
    /// does fetch, and `remove` clears it with the link.
    static func shareURL(timerID: String) -> URL? {
        (defaults?.dictionary(forKey: shareURLKey)?[timerID] as? String).flatMap(URL.init(string:))
    }

    /// The owner's share was last confirmed view only (`CloudSyncController.prepareShare`).
    /// When the share sheet can't reach iCloud, it shows "Couldn't make a view-only link"
    /// for such a timer instead of offering a copy anyone can change.
    static func isShareViewOnly(timerID: String) -> Bool {
        (defaults?.array(forKey: shareViewOnlyKey) as? [String])?.contains(timerID) == true
    }

    static func setShareViewOnly(_ viewOnly: Bool, timerID: String) {
        marksLock.withLock {
            var ids = Set(defaults?.array(forKey: shareViewOnlyKey) as? [String] ?? [])
            guard ids.contains(timerID) != viewOnly else { return }
            if viewOnly { ids.insert(timerID) } else { ids.remove(timerID) }
            defaults?.set(Array(ids), forKey: shareViewOnlyKey)
        }
    }

    static func setShareURL(_ url: URL?, timerID: String) {
        marksLock.withLock {
            var urls = defaults?.dictionary(forKey: shareURLKey) as? [String: String] ?? [:]
            guard urls[timerID] != url?.absoluteString else { return }
            urls[timerID] = url?.absoluteString
            defaults?.set(urls, forKey: shareURLKey)
        }
    }

    // MARK: - Pending owner deletes

    /// Undo of a removal that was leaving a share, with the timer's link gone since: the
    /// owner deleted it for everyone (or stopped sharing) during the Undo window — a pull
    /// applied that and dropped the link. Undo then says so instead of restoring a copy
    /// that no longer follows anyone (owner's call F11, 2026-12-17).
    /// `hadLink`: the timer was in iCloud when removed. Its link gone by Undo means it
    /// was deleted elsewhere meanwhile (the owner, or another of this person's devices):
    /// restored unlinked, Sync with iCloud uploaded it again to every device (removal
    /// audit #9).
    static func undoFindsShareGone(leftShare: Bool, linkNow: CloudLink?, hadLink: Bool = false) -> Bool {
        (leftShare || hadLink) && linkNow == nil
    }

    /// Signed in to another Apple ID (`CloudSyncController.checkAccount`): deletes and
    /// leaves queued for the old account's records, and its left marks, mean nothing
    /// in the new one; retried there they only fail, every pull.
    static func forgetQueuedWorkAfterAccountChange() {
        lock.withLock {
            defaults?.removeObject(forKey: pendingDeleteKey)
            defaults?.removeObject(forKey: pendingLeaveKey)
        }
        marksLock.withLock { defaults?.removeObject(forKey: leftKey) }
    }

    private static let pendingDeleteKey = "cloudPendingDeletes"

    /// Owner "Delete for Everyone" requests whose CloudKit delete hasn't succeeded yet
    /// (offline, no account, server error). The CloudLink itself is dropped immediately,
    /// so without this an offline delete never reached the other participants and could
    /// not be retried. `CloudSyncController.retryPendingDeletes` drains it.
    static func pendingDeletes() -> [CloudLink] {
        guard let data = defaults?.data(forKey: pendingDeleteKey) else { return [] }
        return (try? JSONDecoder().decode([CloudLink].self, from: data)) ?? []
    }

    static func addPendingDelete(_ link: CloudLink) {
        lock.withLock {
            var links = pendingDeletes().filter { $0.timerID != link.timerID }
            links.append(link)
            defaults?.set(try? JSONEncoder().encode(links), forKey: pendingDeleteKey)
        }
    }

    static func removePendingDelete(timerID: String) {
        lock.withLock {
            let links = pendingDeletes()
            guard links.contains(where: { $0.timerID == timerID }) else { return }
            defaults?.set(try? JSONEncoder().encode(links.filter { $0.timerID != timerID }), forKey: pendingDeleteKey)
        }
    }

    // MARK: - Leaving a share (Remove from My Timers)

    private static let pendingLeaveKey = "cloudPendingLeaves"

    /// Participant removals whose leave (deleting the share from the shared database,
    /// what Remove Me does) hasn't reached iCloud yet. Before this a removal only hid the
    /// timer: the owner kept seeing the person as joined, and their other devices kept
    /// it (audit 2026-12-17, sync F3). Drained with the owner deletes.
    static func pendingLeaves() -> [CloudLink] {
        guard let data = defaults?.data(forKey: pendingLeaveKey) else { return [] }
        return (try? JSONDecoder().decode([CloudLink].self, from: data)) ?? []
    }

    static func addPendingLeave(_ link: CloudLink) {
        OfferTrace.note(link.timerID, "pendingLeave")
        lock.withLock {
            var links = pendingLeaves().filter { $0.timerID != link.timerID }
            links.append(link)
            defaults?.set(try? JSONEncoder().encode(links), forKey: pendingLeaveKey)
        }
    }

    static func removePendingLeave(timerID: String) {
        lock.withLock {
            let links = pendingLeaves()
            guard links.contains(where: { $0.timerID == timerID }) else { return }
            defaults?.set(try? JSONEncoder().encode(links.filter { $0.timerID != timerID }), forKey: pendingLeaveKey)
        }
    }

    // MARK: - Left shares (participant-side tombstones)

    private static let leftKey = "cloudLinksLeft"

    /// A participant deleting a shared timer only drops its local copy + CloudLink —
    /// it never touches the shared record (that would delete it for everyone). But the
    /// shared database still reports that record's later changes, so without this the
    /// timer reappeared the next time the owner paused/extended it.
    /// `CloudSyncController.pullChanges` skips records for these ids; re-accepting the
    /// share (opening its link again) clears the mark.
    /// One writer at a time for the left marks and Undo marks (read-modify-write of
    /// App Group arrays; `clearLeft` runs on CloudKit callback threads too).
    private static let marksLock = AppGroupLock("CloudLinkMarks")

    static func markLeft(timerID: String) {
        OfferTrace.note(timerID, "markLeft")
        marksLock.lock(); defer { marksLock.unlock() }
        var ids = Set(defaults?.stringArray(forKey: leftKey) ?? [])
        guard ids.insert(timerID).inserted else { return }
        defaults?.set(Array(ids), forKey: leftKey)
    }

    /// Removed with its 5 s Undo still offered (app or Messages — App Group, so the
    /// app's push-handler pull sees a Messages removal too). Marked left so a pull can't
    /// bring it back, but a pull in that window also saved its change tokens, so a
    /// remote change it skipped (a Pause) was gone for good once Undo restored the old
    /// copy. `pullChanges` keeps its tokens while one of these is pending. Each mark
    /// expires on its own (`undoPendingLifetime`), in case the process dies mid-window.
    private static let undoPendingKey = "cloudUndoPending"
    static let undoPendingLifetime: TimeInterval = 15

    static func setUndoPending(timerID: String, _ pending: Bool, now: Date = Date()) {
        setMark(undoPendingKey, timerID: timerID, pending, lifetime: undoPendingLifetime, now: now)
    }

    static func isUndoPending(timerID: String, now: Date = Date()) -> Bool {
        hasMark(undoPendingKey, timerID: timerID, now: now)
    }

    static func undoPendingIDs(now: Date = Date()) -> Set<String> {
        let marks = (defaults?.dictionary(forKey: undoPendingKey) as? [String: Double]) ?? [:]
        return Set(marks.filter { $0.value > now.timeIntervalSince1970 }.keys)
    }

    /// A push of this timer is running or queued in some process (app, Messages, an
    /// intent). `PushQueue.isBusy` sees only its own process: the notification service
    /// stored a pulled copy over a tap whose push the app still had in flight, and the
    /// settle then left the stale copy (the phone showed running, everyone else paused).
    /// Pulls skip such timers and keep their tokens. Expires on its own if the process
    /// dies mid-push.
    private static let pushInFlightKey = "cloudPushInFlight"
    static let pushInFlightLifetime: TimeInterval = 60

    static func setPushInFlight(timerID: String, _ inFlight: Bool, now: Date = Date()) {
        setMark(pushInFlightKey, timerID: timerID, inFlight, lifetime: pushInFlightLifetime, now: now)
        if !inFlight { setMark(pushSettledKey, timerID: timerID, true, lifetime: pushSettledLifetime, now: now) }
    }

    /// When a push of this timer last settled (any process). A pull that began before it
    /// fetched the record before that push's save, and storing it put the older copy over
    /// the settled one (a pause undone here, ringing at the old time) until a later pull
    /// (audit 2026-12-17, sync F6).
    private static let pushSettledKey = "cloudPushSettled"
    private static let pushSettledLifetime: TimeInterval = 600

    static func pushSettled(timerID: String, since date: Date, now: Date = Date()) -> Bool {
        guard hasMark(pushSettledKey, timerID: timerID, now: now),
              let until = (defaults?.dictionary(forKey: pushSettledKey) as? [String: Double])?[timerID] else { return false }
        return until - pushSettledLifetime >= date.timeIntervalSince1970
    }

    /// A push of this timer failed for a passing reason (offline, iCloud busy, a second
    /// conflict) and is owed, with the action it named. Before this nothing re-sent it:
    /// a pause made offline stayed on this phone only, and the next pull put the
    /// server's copy over it (audit 2026-12-17, S2). While owed, pulls leave the stored
    /// copy alone; the app re-sends it on its next pull (`retryOwedPushes`), through the
    /// usual merge. Each failed retry renews it; untouched, it expires after a week, so
    /// a push that can't go doesn't hold the timer's pulls back for ever. (A day lost a
    /// change made offline when Timer wasn't opened again within it: the pull then put
    /// the server's copy over it.)
    private static let pushOwedKey = "cloudPushOwed"
    private static let pushOwedActionKey = "cloudPushOwedAction"
    static let pushOwedLifetime: TimeInterval = 7 * 86_400

    static func setPushOwed(timerID: String, action: String?, now: Date = Date()) {
        setMark(pushOwedKey, timerID: timerID, action != nil, lifetime: pushOwedLifetime, now: now)
        marksLock.lock(); defer { marksLock.unlock() }
        var actions = (defaults?.dictionary(forKey: pushOwedActionKey) as? [String: String]) ?? [:]
        guard actions[timerID] != action else { return }
        actions[timerID] = action
        defaults?.set(actions, forKey: pushOwedActionKey)
    }

    /// The action of the push owed for this timer, nil when none is owed.
    static func owedPush(timerID: String, now: Date = Date()) -> String? {
        guard hasMark(pushOwedKey, timerID: timerID, now: now) else { return nil }
        return (defaults?.dictionary(forKey: pushOwedActionKey) as? [String: String])?[timerID] ?? "updated"
    }

    static func owedPushes(now: Date = Date()) -> [String: String] {
        let marks = (defaults?.dictionary(forKey: pushOwedKey) as? [String: Double]) ?? [:]
        let actions = (defaults?.dictionary(forKey: pushOwedActionKey) as? [String: String]) ?? [:]
        return Dictionary(uniqueKeysWithValues: marks.filter { $0.value > now.timeIntervalSince1970 }.map { ($0.key, actions[$0.key] ?? "updated") })
    }

    static func isPushInFlight(timerID: String, now: Date = Date()) -> Bool {
        hasMark(pushInFlightKey, timerID: timerID, now: now)
    }

    /// A share link for this timer is being accepted (app or Messages). With Sync with
    /// iCloud on, a push in that window found no link and uploaded a private copy, which
    /// the person's other devices then linked as their own and diverged from the share.
    /// `adoptOwnTimer` waits for the accept instead.
    private static let acceptInFlightKey = "cloudAcceptInFlight"
    static let acceptInFlightLifetime: TimeInterval = 30

    /// Live links whose accept failed (offline, iCloud slow) for a timer that was added as
    /// a copy: the link to try again on the next foreground, for two weeks. It used to
    /// stay a copy for good, saying "Shared timer from a link" (audit 2026-12-19, M6).
    private static let acceptRetryKey = "acceptRetries.v1"
    static let acceptRetryLifetime: TimeInterval = 14 * 86400

    static func setAcceptRetry(timerID: String, link: URL?, now: Date = Date()) {
        marksLock.lock(); defer { marksLock.unlock() }
        var all = (defaults?.dictionary(forKey: acceptRetryKey) as? [String: [String: Any]]) ?? [:]
        all = all.filter { (($0.value["at"] as? Double) ?? 0) > now.timeIntervalSince1970 - acceptRetryLifetime }
        all[timerID] = link.map { ["url": $0.absoluteString, "at": now.timeIntervalSince1970] }
        defaults?.set(all, forKey: acceptRetryKey)
    }

    /// Where `ShareInvites.PendingRequests` keeps join requests (App Group). Read here
    /// too, by `isJoiningSomeoneElses`, since the sync code can't see ShareInvites.
    static let joinRequestsKey = "shareAccessRequests.v1"

    /// A copy this phone is still trying to join someone else's share of: a failed accept
    /// to retry, or a join request waiting for the owner (14 days, as PendingRequests).
    static func isJoiningSomeoneElses(timerID: String, now: Date = Date()) -> Bool {
        if acceptRetries(now: now)[timerID] != nil { return true }
        struct Asked: Decodable { let askedAt: Date }
        guard let data = defaults?.data(forKey: joinRequestsKey),
              let asked = (try? JSONDecoder().decode([String: Asked].self, from: data))?[timerID] else { return false }
        return now.timeIntervalSince(asked.askedAt) < 14 * 24 * 3600
    }

    static func acceptRetries(now: Date = Date()) -> [String: URL] {
        let all = (defaults?.dictionary(forKey: acceptRetryKey) as? [String: [String: Any]]) ?? [:]
        return all.reduce(into: [:]) { result, entry in
            guard (entry.value["at"] as? Double ?? 0) > now.timeIntervalSince1970 - acceptRetryLifetime,
                  let text = entry.value["url"] as? String, let url = URL(string: text) else { return }
            result[entry.key] = url
        }
    }

    /// Shares this person stopped (by share record name), for a day: a pull that read the
    /// record before the stop wrote the dead share back onto the link, and the timer read
    /// as shared, with "Delete for Everyone", until the next foreground (audit M5).
    private static let stoppedSharesKey = "stoppedShares.v1"
    static func rememberStoppedShare(_ shareRecordName: String, now: Date = Date()) {
        setMark(stoppedSharesKey, timerID: shareRecordName, true, lifetime: 86400, now: now)
    }
    static func isStoppedShare(_ shareRecordName: String?, now: Date = Date()) -> Bool {
        guard let shareRecordName else { return false }
        return hasMark(stoppedSharesKey, timerID: shareRecordName, now: now)
    }

    static func setAcceptInFlight(timerID: String, _ inFlight: Bool, now: Date = Date()) {
        setMark(acceptInFlightKey, timerID: timerID, inFlight, lifetime: acceptInFlightLifetime, now: now)
    }

    static func isAcceptInFlight(timerID: String, now: Date = Date()) -> Bool {
        hasMark(acceptInFlightKey, timerID: timerID, now: now)
    }

    /// Shared-with-you timers a pull removed (owner removed this person, stopped
    /// sharing or deleted it; iCloud doesn't say which), waiting to be told once on this
    /// phone (E4, owner's pick B). Timer id → label; kept a day.
    private static let goneSharesKey = "goneSharedTimers.v1"
    static func noteGoneShares(_ labels: [String: String], now: Date = Date()) {
        guard !labels.isEmpty else { return }
        marksLock.lock(); defer { marksLock.unlock() }
        var notes = (defaults?.dictionary(forKey: goneSharesKey) as? [String: [String: Any]]) ?? [:]
        notes = notes.filter { (($0.value["at"] as? Double) ?? 0) > now.timeIntervalSince1970 - 86400 }
        for (id, label) in labels { notes[id] = ["label": label, "at": now.timeIntervalSince1970] }
        defaults?.set(notes, forKey: goneSharesKey)
    }

    /// The labels waiting to be told, oldest first; they're forgotten as they're read.
    static func takeGoneShares(now: Date = Date()) -> [String] {
        marksLock.lock(); defer { marksLock.unlock() }
        let notes = (defaults?.dictionary(forKey: goneSharesKey) as? [String: [String: Any]]) ?? [:]
        defaults?.removeObject(forKey: goneSharesKey)
        return notes.values
            .filter { (($0["at"] as? Double) ?? 0) > now.timeIntervalSince1970 - 86400 }
            .sorted { (($0["at"] as? Double) ?? 0) < (($1["at"] as? Double) ?? 0) }
            .compactMap { $0["label"] as? String }
    }

    /// Shared floating celebrations whose next run was made on this phone (Next year,
    /// Repeat), with that run's end as stored: kept here, never sent (K1). An Edit that
    /// moves the date drops it, so a deliberate new date reaches everyone. Kept 400 days.
    private static let localRunsKey = "localCelebrationRuns.v1"
    /// The clock each mark was made on: a floating run's instant moves with the phone's
    /// time zone, so "the date moved" is judged on that clock.
    private static let localRunZonesKey = "localCelebrationRunZones.v1"
    static func setLocalRun(timerID: String, end: Date?, zone: TimeZone = .current, now: Date = Date()) {
        marksLock.lock(); defer { marksLock.unlock() }
        var all = (defaults?.dictionary(forKey: localRunsKey) as? [String: [Double]]) ?? [:]
        all = all.filter { ($0.value.last ?? 0) > now.timeIntervalSince1970 - 400 * 86400 }
        all[timerID] = end.map { [$0.timeIntervalSince1970, now.timeIntervalSince1970] }
        defaults?.set(all, forKey: localRunsKey)
        var zones = (defaults?.dictionary(forKey: localRunZonesKey) as? [String: String]) ?? [:]
        zones = zones.filter { all[$0.key] != nil }
        zones[timerID] = end == nil ? nil : zone.identifier
        defaults?.set(zones, forKey: localRunZonesKey)
    }
    static func localRunZone(timerID: String) -> TimeZone? {
        ((defaults?.dictionary(forKey: localRunZonesKey) as? [String: String])?[timerID]).flatMap(TimeZone.init(identifier:))
    }
    static func localRunEnd(timerID: String, now: Date = Date()) -> Date? {
        let all = (defaults?.dictionary(forKey: localRunsKey) as? [String: [Double]]) ?? [:]
        guard let entry = all[timerID], entry.count == 2, entry[1] > now.timeIntervalSince1970 - 400 * 86400 else { return nil }
        return Date(timeIntervalSince1970: entry[0])
    }

    /// Per-timer expiry times in the App Group, shared by every process.
    private static func setMark(_ key: String, timerID: String, _ on: Bool, lifetime: TimeInterval, now: Date) {
        marksLock.lock(); defer { marksLock.unlock() }
        var marks = (defaults?.dictionary(forKey: key) as? [String: Double]) ?? [:]
        marks = marks.filter { $0.value > now.timeIntervalSince1970 }
        marks[timerID] = on ? now.addingTimeInterval(lifetime).timeIntervalSince1970 : nil
        defaults?.set(marks, forKey: key)
    }

    private static func hasMark(_ key: String, timerID: String, now: Date) -> Bool {
        guard let until = (defaults?.dictionary(forKey: key) as? [String: Double])?[timerID] else { return false }
        return until > now.timeIntervalSince1970
    }

    static func hasLeft(timerID: String) -> Bool {
        (defaults?.stringArray(forKey: leftKey) ?? []).contains(timerID)
    }

    static func clearLeft(timerID: String) {
        // A re-join (or Undo): a queued leave would take the person off it again.
        removePendingLeave(timerID: timerID)
        marksLock.lock(); defer { marksLock.unlock() }
        guard let ids = defaults?.stringArray(forKey: leftKey), ids.contains(timerID) else { return }
        defaults?.set(ids.filter { $0 != timerID }, forKey: leftKey)
    }

    static func all() -> [String: CloudLink] {
        guard let data = defaults?.data(forKey: key),
              let decoded = try? JSONDecoder().decode([String: CloudLink].self, from: data) else {
            return [:]
        }
        return decoded
    }

    private static func persist(_ links: [String: CloudLink]) {
        guard let data = try? JSONEncoder().encode(links) else { return }
        defaults?.set(data, forKey: key)
    }
}

/// This phone's memory of one timer's invites (ShareInvites.swift): the names typed when
/// inviting and who has joined. iCloud turns a member who left back into an unused
/// invite, so "Removed it" is only known here. Never synced: the owner's other devices
/// don't show these. Here rather than in ShareInvites.swift so `CloudLinkStore.remove`
/// (account change, delete) clears it in every target.
struct ShareInviteMemory: Codable, Equatable {
    var labels: [String: String] = [:]
    /// participantID → their name (or label) when last seen joined.
    var joined: [String: String] = [:]
    /// participantID → who to show as "Removed it", until the owner clears it.
    var removed: [String: String] = [:]
    /// participantID → what they could do ("view"/"change"), so "Invite Again" offers the same.
    var lastAccess: [String: String] = [:]
    /// Ids of people asking to join who were already announced (one alert each).
    var announced: [String] = []
    /// participantID → when its invite was made (seconds since 1970), until it shows up in
    /// the share: its typed name and rights are kept meanwhile, so an invite that lands
    /// after a timeout (or after a pull read the share first) keeps its name.
    var pendingInvites: [String: Double] = [:]
    /// participantID → when a send gave up on its invite (Cancel, a copy sent instead):
    /// its link went to nobody, so it's cancelled whenever it shows up in the share, by
    /// whichever process reads the share next (Messages may end before it lands).
    var abandoned: [String: Double] = [:]
    /// Who is on the share, as last read (People, the owner's pull, an answer to a
    /// request, the foreground check), so the Shared tab can show it without iCloud.
    var summary: PeopleSummary?
    /// The owner's name, on a timer shared with this person: read at accept and when
    /// permissions are refreshed. Names only, never contact details.
    var ownerName: String?

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        labels = (try? c.decodeIfPresent([String: String].self, forKey: .labels)) ?? [:]
        joined = (try? c.decodeIfPresent([String: String].self, forKey: .joined)) ?? [:]
        removed = (try? c.decodeIfPresent([String: String].self, forKey: .removed)) ?? [:]
        lastAccess = (try? c.decodeIfPresent([String: String].self, forKey: .lastAccess)) ?? [:]
        announced = (try? c.decodeIfPresent([String].self, forKey: .announced)) ?? []
        pendingInvites = (try? c.decodeIfPresent([String: Double].self, forKey: .pendingInvites)) ?? [:]
        abandoned = (try? c.decodeIfPresent([String: Double].self, forKey: .abandoned)) ?? [:]
        summary = try? c.decodeIfPresent(PeopleSummary.self, forKey: .summary)
        ownerName = try? c.decodeIfPresent(String.self, forKey: .ownerName)
    }
}

/// A share's people, reduced to what a row shows. Names are only those iCloud gave or
/// the owner typed; counts include people without one.
struct PeopleSummary: Codable, Equatable {
    var joinedNames: [String] = []
    var joined = 0
    /// Invites sent and not opened yet (and people let in who haven't joined).
    var notOpened = 0
    var askingNames: [String] = []
    var asking = 0

    init(joinedNames: [String] = [], joined: Int = 0, notOpened: Int = 0, askingNames: [String] = [], asking: Int = 0) {
        self.joinedNames = joinedNames; self.joined = joined; self.notOpened = notOpened
        self.askingNames = askingNames; self.asking = asking
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        joinedNames = (try? c.decodeIfPresent([String].self, forKey: .joinedNames)) ?? []
        joined = (try? c.decodeIfPresent(Int.self, forKey: .joined)) ?? 0
        notOpened = (try? c.decodeIfPresent(Int.self, forKey: .notOpened)) ?? 0
        askingNames = (try? c.decodeIfPresent([String].self, forKey: .askingNames)) ?? []
        asking = (try? c.decodeIfPresent(Int.self, forKey: .asking)) ?? 0
    }
}

enum ShareInviteMemoryStore {
    static var defaults = UserDefaults(suiteName: "group.com.lokesh.sharedTimer")
    private static let key = "shareInviteMemory.v1"
    private static let lock = AppGroupLock("ShareInviteMemory")

    private static func all() -> [String: ShareInviteMemory] {
        guard let data = defaults?.data(forKey: key) else { return [:] }
        return (try? JSONDecoder().decode([String: ShareInviteMemory].self, from: data)) ?? [:]
    }

    static func get(_ timerID: String) -> ShareInviteMemory {
        // Unlocked, like the other reads: one key is read whole.
        all()[timerID] ?? ShareInviteMemory()
    }

    static func update(_ timerID: String, _ change: (inout ShareInviteMemory) -> Void) {
        lock.withLock {
            var everything = all()
            var memory = everything[timerID] ?? ShareInviteMemory()
            change(&memory)
            everything[timerID] = memory == ShareInviteMemory() ? nil : memory
            if let data = try? JSONEncoder().encode(everything) { defaults?.set(data, forKey: key) }
        }
    }

    /// Forgets the timer's invites and its requests to join not announced yet (Stop
    /// Sharing, `CloudLinkStore.remove` — delete, account change). Not under `lock`: the
    /// heard list's lock is taken before this one elsewhere.
    static func remove(_ timerID: String) {
        update(timerID) { $0 = ShareInviteMemory() }
        CloudSyncController.forgetHeardRequests(timerID: timerID)
    }
}

/// A lock that also holds other processes off: an `NSLock` for this process's threads
/// plus an exclusive `flock` on a file in the App Group container, like
/// `TimerStore.withWriteLock`. The app, Messages and the notification service all
/// read-modify-write the same App Group dictionaries (links, marks, invite memory,
/// tags), and an in-process lock alone let one process's write drop another's — a
/// removed link could come back (audit 2026-12-17, sync F9). Not re-entrant, like
/// `NSLock`. Runs unlocked across processes if the container can't be opened.
final class AppGroupLock: NSLocking, @unchecked Sendable {
    private let threads = NSLock()
    private let path: String?
    private var fd: Int32 = -1

    init(_ name: String) {
        path = FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: "group.com.lokesh.sharedTimer")?
            .appendingPathComponent("\(name).lock").path
    }

    func lock() {
        threads.lock()
        guard let path else { return }
        // Opened per hold: a descriptor kept open would be shared by this process's
        // threads, and flock grants a held lock to its own descriptor again.
        fd = open(path, O_CREAT | O_RDWR, 0o644)
        guard fd >= 0 else { return }
        while flock(fd, LOCK_EX) != 0 && errno == EINTR {}
    }

    func unlock() {
        if fd >= 0 {
            flock(fd, LOCK_UN)
            close(fd)
            fd = -1
        }
        threads.unlock()
    }
}

/// Timer ids Messages keeps in the App Group for two weeks (at most 500, newest kept),
/// so they outlive the extension's process. Each is kept for the bubble (its link) it
/// was seen through: a bubble still selected when Messages comes back is the same link,
/// while a newer bubble of the same timer (an update, a Repeat) is a new one and opens it
/// again (cross-check N1). Without a bubble it covers every bubble of the timer.
final class PersistedIDSet {
    private let key: String
    private let defaults: UserDefaults?
    private static let lifetime: TimeInterval = 14 * 86400
    private static let lock = AppGroupLock("PersistedIDSet")

    init(key: String, defaults: UserDefaults? = UserDefaults(suiteName: "group.com.lokesh.sharedTimer")) {
        self.key = key
        self.defaults = defaults
    }

    /// "id" alone (older builds, or no bubble) matches every bubble of it.
    static func entryKey(_ id: String, bubble: URL?) -> String {
        bubble.map { id + "\n" + $0.absoluteString } ?? id
    }

    static func matches(_ entry: String, id: String, bubble: URL?) -> Bool {
        entry == id || (bubble != nil && entry == entryKey(id, bubble: bubble))
    }

    private func load(now: Date = Date()) -> [String: Double] {
        let all = (defaults?.dictionary(forKey: key) as? [String: Double]) ?? [:]
        return all.filter { $0.value > now.timeIntervalSince1970 - Self.lifetime }
    }

    private func save(_ all: [String: Double]) {
        let kept = all.count > 500 ? Dictionary(uniqueKeysWithValues: all.sorted { $0.value > $1.value }.prefix(500).map { ($0.key, $0.value) }) : all
        defaults?.set(kept, forKey: key)
    }

    func contains(_ id: String, bubble: URL?) -> Bool {
        load().keys.contains { Self.matches($0, id: id, bubble: bubble) }
    }

    /// Any bubble of it.
    func containsAny(_ id: String) -> Bool {
        load().keys.contains { $0 == id || $0.hasPrefix(id + "\n") }
    }

    func insert(_ id: String, bubble: URL?, now: Date = Date()) {
        Self.lock.lock(); defer { Self.lock.unlock() }
        var all = load(now: now)
        all[Self.entryKey(id, bubble: bubble)] = now.timeIntervalSince1970
        save(all)
    }

    /// Every bubble of it.
    func remove(_ id: String) {
        Self.lock.lock(); defer { Self.lock.unlock() }
        var all = load()
        let before = all.count
        all = all.filter { $0.key != id && !$0.key.hasPrefix(id + "\n") }
        guard all.count != before else { return }
        save(all)
    }
}


/// DEBUG only: what happened to an offered share on a test phone, read back by the
/// two-phone tests' `link-of` role (a device's system log can't be read from the Mac
/// here). Each note carries its callers. Nothing in release builds.
enum OfferTrace {
    static let key = "debugOfferTrace.v1"
    static func note(_ timerID: @autoclosure () -> String, _ event: @autoclosure () -> String) {
        #if DEBUG
        let timerID = timerID(), event = event()
        let callers = Thread.callStackSymbols.dropFirst(2).prefix(3)
            .map { $0.split(separator: " ", omittingEmptySubsequences: true).dropFirst(3).first.map(String.init) ?? "?" }
            .joined(separator: "<")
        let defaults = UserDefaults(suiteName: "group.com.lokesh.sharedTimer")
        var lines = defaults?.stringArray(forKey: key) ?? []
        lines.append("\(timerID.prefix(8)) \(Date().timeIntervalSince1970) \(event) [\(callers)]")
        defaults?.set(Array(lines.suffix(80)), forKey: key)
        #endif
    }
    static func lines(for timerID: String) -> [String] {
        (UserDefaults(suiteName: "group.com.lokesh.sharedTimer")?.stringArray(forKey: key) ?? [])
            .filter { $0.hasPrefix(String(timerID.prefix(8))) }
    }
}
