//
//  Audit1015Tests.swift
//  sharedTimerTests
//
//  Fixes from the 2026-12-17 audit (branch fixes-1015). Each test failed on the
//  code before its fix.
//

import CloudKit
import Foundation
import Testing
import UserNotifications
@testable import sharedTimer

@Suite(.serialized)
struct Audit1015Tests {
    /// A1: Stop on a buzz-only phase notification re-armed the raw stored copy of a
    /// sequence. When the stored copy still sat on an earlier ringing phase (Timer not
    /// opened since), its window was empty (remaining 0), so every later phase's alert
    /// was cancelled and none planned again. The re-arm only exists for the TV hand-off,
    /// which never covers sequences or repeating countdowns.
    @Test func stopOnABuzzOnlyPhaseNeverRearmsASequence() {
        let phases = [SequencePhase(label: "Focus", duration: 60, alarmEnabled: true, vibrationEnabled: false),
                      SequencePhase(label: "Break", duration: 60, alarmEnabled: false, vibrationEnabled: true)]
        var stale = TimerPayload.composeSequence(phases: phases, loopCount: 3)
        // Stored copy still on phase 0, which ended 90 s ago (the Break notification fired).
        stale.endDate = Date().addingTimeInterval(-90)
        #expect(stale.alarmEnabled)
        #expect(AppDelegate.stopRearm(stale, heldForTV: false) == nil)
        #expect(AppDelegate.stopRearm(stale, heldForTV: true) == nil)
    }

    @Test func stopNeverRearmsARepeatingCountdown() {
        let yearly = TimerPayload.composeAnnual(label: "Birthday", targetDate: Date().addingTimeInterval(-30), frequency: .yearly)
        #expect(yearly.recurrence != nil)
        #expect(AppDelegate.stopRearm(yearly, heldForTV: false) == nil)
    }

    @Test func stopStillRearmsAPlainTimerSoTheTVBackupIsDropped() {
        var plain = TimerPayload(label: "Pasta", duration: 60)
        plain.endDate = Date().addingTimeInterval(-10)
        #expect(AppDelegate.stopRearm(plain, heldForTV: false)?.id == plain.id)
        plain.alarmEnabled = false
        #expect(AppDelegate.stopRearm(plain, heldForTV: false) == nil)
        #expect(AppDelegate.stopRearm(plain, heldForTV: true)?.id == plain.id)
    }

    /// A5: Stop on a notification for a finish the timer has since moved past
    /// (repeated, extended, resumed) must not mark the next finish stopped.
    @Test func stopOnAStaleNotificationDoesNotStopTheNextFinish() {
        var plain = TimerPayload(label: "Pasta", duration: 60)
        plain.endDate = Date().addingTimeInterval(-5)
        #expect(AppDelegate.stopAcknowledges(plain))
        let repeated = plain.repeated()
        #expect(!AppDelegate.stopAcknowledges(repeated))
        #expect(!AppDelegate.stopAcknowledges(repeated.paused()))
        #expect(!AppDelegate.stopAcknowledges(plain.extended(by: 300)))
    }

    /// S1: a push reserved with its save marks the timer in flight at once — pulls skip
    /// it — but doesn't start until opened (after arming), and settles after that.
    @Test func aReservedPushHoldsTheTimerInFlightUntilSent() async {
        let id = UUID().uuidString
        let payload = TimerPayload(id: id, label: "Pasta", duration: 60)
        defer { CloudLinkStore.setPushInFlight(timerID: id, false) }
        #expect(!CloudSyncController.pullSkipsForPush(timerID: id))
        let push = CloudSyncController.reservePush(payload, action: "paused")
        #expect(CloudLinkStore.isPushInFlight(timerID: id))
        // The pull's own check: a reserved, unopened push keeps a pulled copy out.
        #expect(CloudSyncController.pullSkipsForPush(timerID: id))
        try? await Task.sleep(for: .milliseconds(200))
        #expect(!push.isFinished)
        #expect(CloudLinkStore.isPushInFlight(timerID: id))
        await push.send()
        #expect(push.isFinished)
        #expect(!CloudLinkStore.isPushInFlight(timerID: id))
        #expect(!CloudSyncController.pullSkipsForPush(timerID: id))
    }

    @Test func aPushQueuedBehindAReservationWaitsForIt() async {
        let id = UUID().uuidString
        let payload = TimerPayload(id: id, label: "Pasta", duration: 60)
        defer { CloudLinkStore.setPushInFlight(timerID: id, false) }
        let first = CloudSyncController.reservePush(payload, action: "paused")
        let second = CloudSyncController.reservePush(payload, action: "extended")
        second.open()
        try? await Task.sleep(for: .milliseconds(200))
        #expect(!second.isFinished)
        await first.send()
        await second.send()
        #expect(second.isFinished)
        #expect(!CloudLinkStore.isPushInFlight(timerID: id))
    }

    /// A2: a finish notification says how loud its occurrence is, so the app in front can
    /// sound one that fell back from AlarmKit (at capacity, failed) while AlarmKit reads
    /// authorized and the in-app loop stays off. A quiet one and reminders carry nothing.
    @Test func finishNotificationsCarryTheirLoudness() {
        let now = Date()
        func kind(alarm: Bool, vibrate: Bool) -> String? {
            let p = TimerPayload(id: UUID().uuidString, label: "Pasta", endDate: now.addingTimeInterval(60), duration: 60,
                                 alarmEnabled: alarm, vibrationEnabled: vibrate)
            return NotificationScheduler.requests(for: p, at: now).first?.content.userInfo[NotificationScheduler.finishLoudnessKey] as? String
        }
        #expect(kind(alarm: true, vibrate: false) == "alarm")
        #expect(kind(alarm: true, vibrate: true) == "alarm")
        #expect(kind(alarm: false, vibrate: true) == "vibrate")
        #expect(kind(alarm: false, vibrate: false) == nil)
    }

    @Test func aFallbackFinishSoundsInFrontOnlyWhenNothingElseDoes() {
        func shows(loud: String? = "alarm", authorized: Bool = true, acknowledged: Bool = false, onTV: Bool = false, alarmKitHasIt: Bool = false) -> Bool {
            AlarmController.presentsFallbackFinishInFront(loudness: loud, authorized: authorized, acknowledged: acknowledged, onTV: onTV, alarmKitHasIt: alarmKitHasIt)
        }
        #expect(shows())
        #expect(shows(loud: "vibrate"))
        #expect(!shows(loud: nil))                 // quiet timer, reminder, older build's notification
        #expect(!shows(authorized: false))         // the in-app loop sounds it
        #expect(!shows(acknowledged: true))
        #expect(!shows(onTV: true))                // the TV sounds it
        #expect(!shows(alarmKitHasIt: true))       // AlarmKit rings it
    }

    @Test func alarmPermissionChangeRearmsOnlyAfterAKnownDifferentState() {
        #expect(!AlarmController.authorizationChanged(last: nil, current: "authorized"))
        #expect(!AlarmController.authorizationChanged(last: "authorized", current: "authorized"))
        #expect(AlarmController.authorizationChanged(last: "denied", current: "authorized"))
        #expect(AlarmController.authorizationChanged(last: "authorized", current: "denied"))
    }

    /// H2: the detail screen's remove button decides from the link read at the tap.
    @Test func removalFollowsTheLinkReadAtTheTap() {
        func link(owner: Bool, share: String?) -> CloudLink {
            CloudLink(timerID: "t", recordName: "t", zoneName: "SharedTimers", zoneOwnerName: "_defaultOwner", isOwner: owner, shareRecordName: share)
        }
        #expect(TimerDetailView.removal(for: nil) == .delete)
        #expect(TimerDetailView.removal(for: link(owner: true, share: nil)) == .delete)       // synced, not shared
        #expect(TimerDetailView.removal(for: link(owner: true, share: "s")) == .deleteForEveryone)
        #expect(TimerDetailView.removal(for: link(owner: false, share: "s")) == .removeMine)
    }

    /// A10: re-arming a finished plain timer keeps its ringing alarm only when the finish
    /// didn't move.
    @Test func aRingingFinishIsKeptOnlyForTheSameEnd() {
        let now = Date()
        let end = now.addingTimeInterval(-5)
        let finished = TimerPayload(id: "t", label: "Pasta", endDate: end, duration: 60)
        #expect(AlarmController.keepsRingingFinish(finished, alerting: true, intendedEnd: end, at: now))
        #expect(!AlarmController.keepsRingingFinish(finished, alerting: false, intendedEnd: end, at: now))
        #expect(!AlarmController.keepsRingingFinish(finished, alerting: true, intendedEnd: end, acknowledged: true, at: now))
        #expect(!AlarmController.keepsRingingFinish(finished, alerting: true, intendedEnd: nil, at: now))
        var stoppedElsewhere = finished
        stoppedElsewhere.endDate = now
        #expect(!AlarmController.keepsRingingFinish(stoppedElsewhere, alerting: true, intendedEnd: end, at: now))
        #expect(!AlarmController.keepsRingingFinish(finished.repeated(at: now), alerting: true, intendedEnd: end, at: now))
        #expect(!AlarmController.keepsRingingFinish(finished.extended(by: 60), alerting: true, intendedEnd: end, at: now))
        var quiet = finished
        quiet.alarmEnabled = false
        quiet.vibrationEnabled = false
        #expect(!AlarmController.keepsRingingFinish(quiet, alerting: true, intendedEnd: end, at: now))
    }

    /// H1/H3: no invite for a deleted timer, one whose delete is on its way, or one whose
    /// share link is being accepted.
    @Test func invitesOnlyForAStoredTimerWithNothingInFlight() {
        #expect(ShareInvites.mayInvite(stored: true, pendingDelete: false, acceptInFlight: false))
        #expect(!ShareInvites.mayInvite(stored: false, pendingDelete: false, acceptInFlight: false))
        #expect(!ShareInvites.mayInvite(stored: true, pendingDelete: true, acceptInFlight: false))
        #expect(!ShareInvites.mayInvite(stored: true, pendingDelete: false, acceptInFlight: true))
    }

    /// Sync F5: a record this phone saved becomes the base only when it describes the
    /// stored copy.
    @Test func aSavedRecordIsTheBaseOnlyWhenItMatchesTheStoredCopy() {
        let id = "audit-1015-base-\(UUID().uuidString)"
        defer { TimerStore.delete(id: id); CloudSyncController.SyncBase.remove(timerID: id) }
        let running = TimerPayload(id: id, label: "Pasta", endDate: Date().addingTimeInterval(600), duration: 600)
        let record = CKRecord(recordType: CloudSyncController.recordType,
                              recordID: CKRecord.ID(recordName: id, zoneID: CKRecordZone.ID(zoneName: CloudSyncController.zoneName, ownerName: CKCurrentUserDefaultName)))
        CloudSyncController.applyFields(from: running, to: record)
        TimerStore.save(running.paused())  // paused here while the upload was on its way
        #expect(!CloudSyncController.SyncBase.storeIfDescribesStored(record, timerID: id))
        #expect(CloudSyncController.SyncBase.load(timerID: id) == nil)
        TimerStore.save(running)
        #expect(CloudSyncController.SyncBase.storeIfDescribesStored(record, timerID: id))
        #expect(CloudSyncController.SyncBase.load(timerID: id) != nil)
    }

    /// Sync F6: a push that settled after a pull began keeps that pull's copy out.
    @Test func aPushSettledDuringAPullKeepsThatPullsCopyOut() async {
        let id = UUID().uuidString
        let payload = TimerPayload(id: id, label: "Pasta", duration: 60)
        let pullStarted = Date()
        await CloudSyncController.reservePush(payload, action: "paused").send()
        #expect(!CloudSyncController.pullSkipsForPush(timerID: id))
        #expect(CloudSyncController.pullSkipsForPush(timerID: id, pullStarted: pullStarted))
        // A pull that began after it settled takes its copy as usual.
        #expect(!CloudSyncController.pullSkipsForPush(timerID: id, pullStarted: Date().addingTimeInterval(1)))
    }

    /// Sync F4 follow-up: a re-tapped link keeps the base the phone already has.
    @Test func acceptSetsTheBaseOnlyOnAFirstJoin() {
        func record(_ name: String, owner: String = "sam") -> CKRecord {
            CKRecord(recordType: CloudSyncController.recordType,
                     recordID: CKRecord.ID(recordName: name, zoneID: CKRecordZone.ID(zoneName: CloudSyncController.zoneName, ownerName: owner)))
        }
        #expect(CloudSyncController.acceptWritesBase(existing: nil, accepted: record("t")))
        #expect(!CloudSyncController.acceptWritesBase(existing: record("t"), accepted: record("t")))
        // A base for this person's own private copy of the same id, not the share's record.
        #expect(CloudSyncController.acceptWritesBase(existing: record("t", owner: CKCurrentUserDefaultName), accepted: record("t")))
    }

    /// M2: a change to a timer deleted meanwhile is dropped, not saved back.
    @Test func aChangeToADeletedTimerIsDropped() {
        let kept = TimerPayload(id: "kept", label: "Pasta", duration: 60)
        #expect(ContentView.isStillStored("kept", in: [kept]))
        #expect(!ContentView.isStillStored("gone", in: [kept]))
    }

    /// B2: Edit can change a countdown's Repeat, including to Never (the only in-app way to
    /// end a series, as the Live Activity's Stop keeps it).
    @Test func editChangesACountdownsRepeat() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let tz = TimeZone(identifier: "America/Los_Angeles")!
        let target = now.addingTimeInterval(3 * 86400)
        let yearly = TimerPayload.composeAnnual(label: "Birthday", targetDate: target, timeZone: tz, frequency: .yearly, at: now)
        let never = yearly.edited(label: "Birthday", alarmEnabled: true, vibrationEnabled: true, repeatFrequency: .some(nil), at: now)
        #expect(never.recurrence == nil)
        #expect(never.endDate == yearly.endDate)
        let monthly = yearly.edited(label: "Birthday", alarmEnabled: true, vibrationEnabled: true, repeatFrequency: .monthly, at: now)
        #expect(monthly.recurrence?.frequency == .monthly)
        #expect(monthly.recurrence?.day == yearly.recurrence?.day)
        #expect(monthly.endDate == yearly.endDate)
        let unchanged = yearly.edited(label: "Birthday 2", alarmEnabled: true, vibrationEnabled: true, at: now)
        #expect(unchanged.recurrence == yearly.recurrence)

        let oneOff = TimerPayload(id: "c", label: "Trip", endDate: target, duration: 3 * 86400, kind: .countdown)
        let weekly = oneOff.edited(label: "Trip", alarmEnabled: true, vibrationEnabled: true, repeatFrequency: .weekly, at: now)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        #expect(weekly.recurrence?.frequency == .weekly)
        #expect(weekly.recurrence?.weekday == calendar.component(.weekday, from: target))
        #expect(weekly.endDate == target)

        // Already over: a new repeat starts at its next occurrence.
        let ended = TimerPayload(id: "d", label: "Standup", endDate: now.addingTimeInterval(-3600), duration: 3600, kind: .countdown)
        let daily = ended.edited(label: "Standup", alarmEnabled: true, vibrationEnabled: true, repeatFrequency: .daily, at: now)
        #expect(daily.endDate > now)
        #expect(daily.endDate.timeIntervalSince(now) <= 86400)

        // Timers and sequences have no Repeat.
        let timer = TimerPayload(id: "t", label: "Pasta", endDate: now.addingTimeInterval(60), duration: 60)
        #expect(timer.edited(label: "Pasta", alarmEnabled: true, vibrationEnabled: true, repeatFrequency: .daily, at: now).recurrence == nil)
    }

    /// A3: a daily, weekly or monthly repeat arms 8 occurrences ahead (alarms and the
    /// notification fallback), each in its own slot; yearly keeps 2.
    @Test func shorterRepeatsArmEightAhead() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let tz = TimeZone(identifier: "Asia/Kolkata")!
        let daily = TimerPayload.composeAnnual(label: "Pill", targetDate: now.addingTimeInterval(600), timeZone: tz, frequency: .daily, at: now)
        let dates = daily.upcomingAnnualDates(limit: AnnualRecurrence.Frequency.daily.armedAhead, at: now)
        #expect(dates.count == 8)
        #expect(NotificationScheduler.requests(for: daily, at: now).count == 8)
        let planned = AlarmController.planAnnualSlots(dates: dates, existing: [:]) { end in
            AlarmController.annualSlotIDs(timerID: daily.id, year: daily.recurrence!.year(of: end), frequency: .daily)
        }
        #expect(Set(planned.map(\.1)).count == 8)
        // Every slot used is one teardown and the remote-stop sweep know about.
        let known = Set(AlarmController.annualAlarmIDs(timerID: daily.id, around: now))
        #expect(planned.allSatisfy { known.contains($0.1) })

        let yearly = TimerPayload.composeAnnual(label: "Birthday", targetDate: now.addingTimeInterval(600), timeZone: tz, frequency: .yearly, at: now)
        #expect(AnnualRecurrence.Frequency.yearly.armedAhead == 2)
        #expect(NotificationScheduler.requests(for: yearly, at: now).count == 2)
    }

    /// S2: a push that failed for a passing reason (offline, iCloud busy, a second
    /// conflict) is owed: pulls leave the timer's stored copy alone until it is re-sent,
    /// and the re-send goes through the usual merge (newer stamp wins a shared field).
    @Test func aFailedPushIsOwedUntilResent() {
        func ck(_ code: CKError.Code) -> Error { CKError(code) }
        for code in [CKError.Code.networkUnavailable, .networkFailure, .serviceUnavailable, .requestRateLimited,
                     .zoneBusy, .accountTemporarilyUnavailable, .serverRecordChanged, .notAuthenticated] {
            #expect(CloudSyncController.pushFailureIsRetryable(ck(code)), "\(code)")
        }
        for code in [CKError.Code.unknownItem, .permissionFailure, .invalidArguments, .zoneNotFound, .userDeletedZone] {
            #expect(!CloudSyncController.pushFailureIsRetryable(ck(code)), "\(code)")
        }
        let id = "owed-\(UUID().uuidString)"
        let recordID = CKRecord.ID(recordName: id)
        let partial = CKError(.partialFailure, userInfo: [CKPartialErrorsByItemIDKey: [recordID: CKError(.networkFailure)]])
        #expect(CloudSyncController.pushFailureIsRetryable(partial))
        #expect(!CloudSyncController.pushFailureIsRetryable(URLError(.badURL)))
        #expect(CloudSyncController.pushFailureIsRetryable(URLError(.notConnectedToInternet)))

        let now = Date()
        #expect(CloudLinkStore.owedPush(timerID: id, now: now) == nil)
        CloudLinkStore.setPushOwed(timerID: id, action: "paused", now: now)
        #expect(CloudLinkStore.owedPush(timerID: id, now: now) == "paused")
        #expect(CloudSyncController.pullSkipsForPush(timerID: id))
        #expect(CloudLinkStore.owedPushes(now: now)[id] == "paused")
        #expect(CloudLinkStore.owedPush(timerID: id, now: now.addingTimeInterval(CloudLinkStore.pushOwedLifetime + 1)) == nil)
        CloudLinkStore.setPushOwed(timerID: id, action: nil, now: now)
        #expect(CloudLinkStore.owedPush(timerID: id, now: now) == nil)
        CloudLinkStore.setPushOwed(timerID: id, action: "extended", now: now)
        CloudLinkStore.remove(timerID: id)
        #expect(CloudLinkStore.owedPush(timerID: id, now: now) == nil)
    }

    /// F7: a zone fetched from scratch reports no deletions. Linked timers whose record
    /// didn't come back are checked directly; only "no such record" removes one.
    @Test func aFromScratchRefetchChecksLinkedRecordsThatDidntComeBack() {
        let mine = CKRecordZone.ID(zoneName: CloudSyncController.zoneName, ownerName: CKCurrentUserDefaultName)
        let theirs = CKRecordZone.ID(zoneName: CloudSyncController.zoneName, ownerName: "_other")
        let links = [
            CloudLink(timerID: "a", recordName: "a", zoneName: mine.zoneName, zoneOwnerName: mine.ownerName, isOwner: true, shareRecordName: nil),
            CloudLink(timerID: "b", recordName: "b", zoneName: mine.zoneName, zoneOwnerName: mine.ownerName, isOwner: true, shareRecordName: nil),
            CloudLink(timerID: "c", recordName: "rc", zoneName: theirs.zoneName, zoneOwnerName: theirs.ownerName, isOwner: false, shareRecordName: "s"),
            CloudLink(timerID: "d", recordName: "rd", zoneName: theirs.zoneName, zoneOwnerName: theirs.ownerName, isOwner: false, shareRecordName: "s"),
        ]
        // Private zone: own links only (a participant's stray private copy never counts).
        let ownMissing = CloudSyncController.linksMissingAfterRefetch(links, zoneID: mine, isPrivate: true, seen: ["a"])
        #expect(ownMissing.map(\.timerID) == ["b"])
        // Shared zone: that owner's zone only, by record name.
        let sharedMissing = CloudSyncController.linksMissingAfterRefetch(links, zoneID: theirs, isPrivate: false, seen: ["rc"])
        #expect(sharedMissing.map(\.timerID) == ["d"])
        // The private database may name its own zone's owner either way.
        let real = CKRecordZone.ID(zoneName: CloudSyncController.zoneName, ownerName: "_abc123")
        #expect(CloudSyncController.linksMissingAfterRefetch(links, zoneID: real, isPrivate: true, seen: []).map(\.timerID).sorted() == ["a", "b"])

        let gone = CKRecord.ID(recordName: "b", zoneID: mine)
        let offline = CKRecord.ID(recordName: "x", zoneID: mine)
        let there = CKRecord.ID(recordName: "y", zoneID: mine)
        let results: [CKRecord.ID: Result<CKRecord, Error>] = [
            gone: .failure(CKError(.unknownItem)),
            offline: .failure(CKError(.networkFailure)),
            there: .success(CKRecord(recordType: "Timer", recordID: there)),
        ]
        #expect(CloudSyncController.recordsProvenGone(results) == [gone])
    }

    /// F3: Remove from My Timers leaves the share once Undo is over (queued, so an
    /// offline removal leaves later). A re-join of that timer drops a queued leave, or
    /// a retry would take the person off a share they just joined again.
    @Test func aQueuedLeaveIsDroppedWhenThePersonRejoins() {
        let id = "leave-\(UUID().uuidString)"
        let link = CloudLink(timerID: id, recordName: "r", zoneName: CloudSyncController.zoneName, zoneOwnerName: "_owner",
                             isOwner: false, shareRecordName: "share")
        #expect(CloudSyncController.leaveStillWanted(currentLink: nil, hasLeft: true, acceptInFlight: false))
        #expect(!CloudSyncController.leaveStillWanted(currentLink: link, hasLeft: true, acceptInFlight: false))
        #expect(!CloudSyncController.leaveStillWanted(currentLink: nil, hasLeft: false, acceptInFlight: false))
        #expect(!CloudSyncController.leaveStillWanted(currentLink: nil, hasLeft: true, acceptInFlight: true))
        // An accept running: the leave stays queued (sent later unless that accept re-joins).
        #expect(CloudSyncController.leaveWaits(currentLink: nil, hasLeft: true, acceptInFlight: true))
        #expect(!CloudSyncController.leaveWaits(currentLink: link, hasLeft: true, acceptInFlight: true))
        // pushDelete drops the link before the leave can run.
        let joined = "joined-\(UUID().uuidString)"
        CloudLinkStore.set(CloudLink(timerID: joined, recordName: "r", zoneName: CloudSyncController.zoneName, zoneOwnerName: "_nobody",
                                     isOwner: false, shareRecordName: "share-\(joined)"))
        CloudSyncController.pushDelete(id: joined)
        #expect(CloudLinkStore.get(timerID: joined) == nil)
        #expect(CloudLinkStore.pendingLeaves().contains { $0.timerID == joined })
        CloudLinkStore.removePendingLeave(timerID: joined)
        CloudLinkStore.clearLeft(timerID: joined)

        CloudLinkStore.addPendingLeave(link)
        #expect(CloudLinkStore.pendingLeaves().contains { $0.timerID == id })
        CloudLinkStore.markLeft(timerID: id)
        CloudLinkStore.clearLeft(timerID: id)        // every re-join path clears "left"
        #expect(!CloudLinkStore.pendingLeaves().contains { $0.timerID == id })
    }

    /// ext F1: All Timers listed a paused timer by the end it had when paused (long
    /// past), so it sat above one about to ring and pushed it into "1 more". Running
    /// (and scheduled) ones come first, soonest first; then paused, least time left first.
    @Test func allTimersListsWhatRingsNextFirst() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let pausedLongAgo = TimerPayload(id: "p", label: "Laundry", endDate: now.addingTimeInterval(-7200), duration: 3600,
                                         pausedRemaining: 1200)
        let pausedShort = TimerPayload(id: "q", label: "Tea", endDate: now.addingTimeInterval(-60), duration: 300, pausedRemaining: 60)
        let soon = TimerPayload(id: "s", label: "Pasta", endDate: now.addingTimeInterval(120), duration: 480)
        let later = TimerPayload(id: "l", label: "Bread", endDate: now.addingTimeInterval(3600), duration: 3600)
        let order = TimerWidgetSnapshot.listOrder([pausedLongAgo, later, pausedShort, soon], at: now).map(\.id)
        #expect(order == ["s", "l", "q", "p"])
    }

    /// Sync F6, second half: the app's pulls run one at a time. A request made while one
    /// runs waits, and everyone who asked meanwhile shares one follow-up pull. A pull
    /// stuck past a minute doesn't hold the others back.
    @Test func appPullsRunOneAtATime() throws {
        let gate = CloudSyncController.PullGate()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        var calls: [String] = []
        let first = try #require(gate.begin({ _, _ in calls.append("first") }, now: t0))
        #expect(gate.begin({ _, _ in calls.append("second") }, now: t0 + 1) == nil)
        #expect(gate.begin({ _, _ in calls.append("third") }, now: t0 + 2) == nil)
        let followUp = try #require(gate.finish(first, now: t0 + 3))
        #expect(followUp.completions.count == 2)
        // The follow-up holds the gate.
        #expect(gate.begin({ _, _ in calls.append("fourth") }, now: t0 + 4) == nil)
        followUp.completions.forEach { $0([], []) }
        #expect(calls == ["second", "third"])
        let last = try #require(gate.finish(followUp.generation, now: t0 + 5))
        #expect(last.completions.count == 1)
        #expect(gate.finish(last.generation, now: t0 + 6) == nil)
        #expect(gate.begin({ _, _ in }, now: t0 + 7) != nil)

        // Stuck: a request a minute later starts its own pull; the stuck finish is ignored.
        let stuckGate = CloudSyncController.PullGate()
        let stuck = try #require(stuckGate.begin({ _, _ in }, now: t0))
        #expect(stuckGate.begin({ _, _ in }, now: t0 + 30) == nil)
        let fresh = try #require(stuckGate.begin({ _, _ in }, now: t0 + 61))
        #expect(!stuckGate.isCurrent(stuck) && stuckGate.isCurrent(fresh))
        #expect(stuckGate.finish(stuck, now: t0 + 90) == nil)
        let waited = try #require(stuckGate.finish(fresh, now: t0 + 91))
        #expect(waited.completions.count == 1)
    }

    /// The in-flight mark other processes read was written once, when a timer's push
    /// queue started, and lapses after a minute. A push waiting longer (arming behind
    /// the AlarmKit prompt) let it lapse, and a Messages or notification-service pull
    /// stored over the tap. The queue now refreshes the mark while it's busy.
    @Test func aLongPushKeepsItsInFlightMarkFresh() async throws {
        let marks = Locked<[Bool]>([])
        let queue = CloudSyncController.PushQueue(refreshEvery: 0.05) { _, busy in marks.withLock { $0.append(busy) } }
        let release = Locked<(() -> Void)?>(nil)
        queue.run("t") { done in release.withLock { $0 = done } }
        // Polled, not a fixed wait: a slow CI runner gave fewer than three refreshes
        // in 300 ms.
        let deadline = Date().addingTimeInterval(5)
        while marks.withLock({ $0.count }) < 3 && Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        let whileBusy = marks.withLock { $0 }
        #expect(whileBusy.count >= 3 && whileBusy.allSatisfy { $0 }, "marks while busy: \(whileBusy)")
        release.withLock { $0 }?()
        let atFinish = marks.withLock { $0.count }
        try await Task.sleep(for: .milliseconds(200))
        let after = marks.withLock { $0 }
        #expect(after.last == false)
        #expect(after.count == atFinish, "refreshed after the queue emptied: \(after)")
    }

    /// Sync F8: subscriptions are saved again once a week; an older build's `true`
    /// (stored as 1) and a missing value are due at once.
    @Test func subscriptionsAreRecheckedWeekly() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(CloudSyncController.subscriptionsDue(registeredAt: 0, now: now))
        #expect(CloudSyncController.subscriptionsDue(registeredAt: 1, now: now))
        #expect(!CloudSyncController.subscriptionsDue(registeredAt: now.timeIntervalSince1970 - 86_400, now: now))
        #expect(CloudSyncController.subscriptionsDue(registeredAt: now.timeIntervalSince1970 - 8 * 86_400, now: now))
        let defaults = UserDefaults(suiteName: "subscriptionsRecheck.test")!
        defaults.set(true, forKey: "k")
        #expect(defaults.double(forKey: "k") == 1)
        defaults.removePersistentDomain(forName: "subscriptionsRecheck.test")
    }

    /// Sync F9: App Group stores written by the app, Messages and the notification
    /// service lock across processes. Two instances with the same name stand in for two
    /// processes (separate in-process locks, one lock file): the second waits.
    @Test func appGroupLockHoldsOffAnotherHolder() async throws {
        let name = "AppGroupLockTest-\(UUID().uuidString.prefix(6))"
        let first = AppGroupLock(name), second = AppGroupLock(name)
        let order = Locked<[String]>([])
        first.lock()
        let waiter = Thread {
            second.lock()
            order.withLock { $0.append("second") }
            second.unlock()
        }
        waiter.start()
        try await Task.sleep(for: .milliseconds(200))
        order.withLock { $0.append("first done") }
        first.unlock()
        // Polled: a slow CI runner may take longer than a fixed wait to wake the waiter.
        let deadline = Date().addingTimeInterval(5)
        while order.withLock({ $0.count }) < 2 && Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(order.withLock { $0 } == ["first done", "second"])
        if let dir = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.lokesh.sharedTimer") {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent("\(name).lock"))
        }
    }

    /// Sync F12: "mine" is CloudKit's modifier, not the display name. Read back on two
    /// phones: this account's change reads `__defaultOwner__` (own zone and a joined
    /// share), anyone else's their user record name.
    @Test func ownChangeIsTheModifierNotTheName() {
        let id = CKRecord.ID(recordName: "x", zoneID: CKRecordZone.ID(zoneName: "SharedTimers", ownerName: CKCurrentUserDefaultName))
        let record = CKRecord(recordType: "Timer", recordID: id)
        #expect(CloudSyncController.changedByThisAccount(record) == nil)
        #expect(CloudSyncController.attributionPhrase(name: "Sam", action: "paused").contains("Sam"))
        #expect(!CloudSyncController.attributionPhrase(name: "Someone", action: "paused").isEmpty)
    }

    /// Sync F10: an unlinked timer whose record is already in iCloud keeps the newer
    /// copy. A Pause made here (newer stamp) goes up instead of being undone.
    @Test func anExistingRecordKeepsTheNewerCopy() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let running = TimerPayload(id: "e", label: "Bread", endDate: t0 + 600, duration: 900, updatedAt: t0)
        let pausedHere = TimerPayload(id: "e", label: "Bread", endDate: t0 + 600, duration: 900, pausedRemaining: 590, updatedAt: t0 + 10)
        #expect(CloudSyncController.existingRecordChoice(local: pausedHere, server: running) == .pushLocal)
        let extendedThere = TimerPayload(id: "e", label: "Bread", endDate: t0 + 900, duration: 900, updatedAt: t0 + 20)
        #expect(CloudSyncController.existingRecordChoice(local: pausedHere, server: extendedThere) == .takeServer)
        let unstamped = TimerPayload(id: "e", label: "Bread", endDate: t0 + 600, duration: 900)
        #expect(CloudSyncController.existingRecordChoice(local: unstamped, server: running) == .takeServer)
        #expect(CloudSyncController.existingRecordChoice(local: running, server: running) == .pushLocal)
    }

    /// iOS drops the oldest pending requests past 64, so a timer's later occurrences
    /// only fill space up to the budget; its first two always go in.
    @Test func laterOccurrencesFitThePendingBudget() {
        #expect(NotificationScheduler.budgetedCount(wanted: 1, others: 63) == 1)
        #expect(NotificationScheduler.budgetedCount(wanted: 2, others: 63) == 2)
        #expect(NotificationScheduler.budgetedCount(wanted: 8, others: 0) == 8)
        #expect(NotificationScheduler.budgetedCount(wanted: 8, others: 41) == 7)
        #expect(NotificationScheduler.budgetedCount(wanted: 8, others: 48) == 2)
        #expect(NotificationScheduler.budgetedCount(wanted: 8, others: 60) == 2)
    }

    /// F11 (owner's call): Undo of leaving a share whose link went away meanwhile (the
    /// owner deleted it for everyone) says so instead of restoring an unlinked copy.
    @Test func undoAfterTheOwnerDeletedItRestoresNothing() {
        let link = CloudLink(timerID: "u", recordName: "u", zoneName: "SharedTimers", zoneOwnerName: "_o", isOwner: false, shareRecordName: "s")
        #expect(CloudLinkStore.undoFindsShareGone(leftShare: true, linkNow: nil))
        #expect(!CloudLinkStore.undoFindsShareGone(leftShare: true, linkNow: link))
        #expect(!CloudLinkStore.undoFindsShareGone(leftShare: false, linkNow: nil))
    }

    /// Sync F14: a write refused for permission marks only a participant view-only —
    /// an owner marked so had nothing that would ever clear it.
    @Test func aRefusedOwnerWriteNeverMakesTheirTimerViewOnly() {
        #expect(CloudSyncController.refusedWriteMeansViewOnly(isOwner: false))
        #expect(!CloudSyncController.refusedWriteMeansViewOnly(isOwner: true))
        #expect(!CloudSyncController.refusedWriteMeansViewOnly(isOwner: nil))
    }

    /// Sync F13: the Watch context stays within its budget, keeping what rings soonest.
    @Test func theWatchContextFitsAndKeepsTheSoonest() throws {
        let now = Date()
        func timer(_ i: Int, end: TimeInterval, paused: TimeInterval? = nil) -> TimerPayload {
            var p = TimerPayload(id: "w\(i)", label: String(repeating: "L", count: 400), endDate: now.addingTimeInterval(end), duration: max(end, 60), kind: .timer)
            if let paused { p.pausedRemaining = paused }
            return p
        }
        var payloads = (0..<400).map { timer($0, end: Double(100 + $0 * 60)) }
        payloads.append(timer(900, end: -3600))            // finished an hour ago
        payloads.append(timer(901, end: 9_999_999, paused: 30)) // paused, 30 s left
        let snapshot = WatchSyncController.watchSnapshot(payloads, at: now)
        let unfitted = try JSONEncoder().encode(snapshot)
        #expect(unfitted.count > WatchSyncController.contextBudget)
        let data = try #require(WatchSyncController.fittedContext(snapshot, at: now))
        #expect(data.count <= WatchSyncController.contextBudget)
        let ids = try JSONSerialization.jsonObject(with: data) as! [[String: Any]]
        let kept = Set(ids.compactMap { $0["id"] as? String })
        #expect(kept.contains("w0"))          // rings soonest
        #expect(kept.contains("w901"))        // paused, kept over far-off running ones
        #expect(!kept.contains("w900"))       // finished goes first
        #expect(!kept.contains("w399"))       // furthest away goes
        #expect(ids.allSatisfy { ($0["label"] as? String)?.count ?? 0 <= 200 })
    }

    /// Alerts F8: on foreground, a quiet sequence now within the scheduled-card window
    /// gets its card; one still further out, or one AlarmKit shows, doesn't.
    @Test func foregroundSchedulesTheCardOfASequenceNowInItsWindow() {
        let now = Date()
        func pending(_ id: String, startsIn: TimeInterval, quiet: Bool = true) -> TimerPayload {
            var p = TimerPayload.composeSequence(phases: [SequencePhase(label: id, duration: 60, alarmEnabled: !quiet, vibrationEnabled: !quiet)],
                                                 loopCount: 1, startDate: now.addingTimeInterval(startsIn))
            p.label = id
            return p
        }
        let within = pending("within", startsIn: 3600)
        let far = pending("far", startsIn: 9 * 3600)
        let loud = pending("loud", startsIn: 3600, quiet: false)
        let quietOnly: (TimerPayload) -> Bool = { !$0.alarmEnabled && !$0.vibrationEnabled }
        #expect(ContentView.needingScheduledCard([within, far, loud], at: now, usesCustomCard: quietOnly).map(\.label) == ["within"])
    }

    /// Alerts F11: Repeat is offered only on the notification of a finish that ends the
    /// run — a plain timer, or a sequence's last occurrence; never a repeating countdown.
    @Test func repeatIsOfferedOnlyWhereItCanRestartTheRun() throws {
        let now = Date()
        let plain = TimerPayload(id: "p", label: "p", endDate: now.addingTimeInterval(60), duration: 60, alarmEnabled: false, vibrationEnabled: true)
        let plainRequest = try #require(NotificationScheduler.requests(for: plain, at: now).first)
        #expect(plainRequest.content.categoryIdentifier == NotificationScheduler.vibrationFinishCategoryID)

        let buzz = SequencePhase(label: "b", duration: 60, alarmEnabled: false, vibrationEnabled: true)
        let sequence = TimerPayload.composeSequence(phases: [buzz, buzz], loopCount: 2)
        let requests = NotificationScheduler.requests(for: sequence, at: now)
        #expect(requests.count == 4)
        #expect(requests.dropLast().allSatisfy { $0.content.categoryIdentifier == NotificationScheduler.vibrationFinishStopOnlyCategoryID })
        #expect(requests.last?.content.categoryIdentifier == NotificationScheduler.vibrationFinishCategoryID)

        var daily = plain
        daily.recurrence = AnnualRecurrence(date: now.addingTimeInterval(60), frequency: .daily)
        #expect(!NotificationScheduler.finishEndsRun(daily, occurrence: nil))
        #expect(!NotificationScheduler.finishEndsRun(daily, occurrence: 0))
    }

    /// Alerts F13: the per-change "is this one of the timer's alarms" check covers the
    /// same ids the rebuilt set did, and after the first call costs no rebuild.
    @Test func derivedAlarmCheckMatchesEveryIdAndStaysCheap() {
        let id = "f13-\(UUID().uuidString)"
        let other = "f13-other"
        let phase = AlarmController.phaseAlarmID(timerID: id, globalIndex: TimerSequenceWire.maximumOccurrences - 1)
        let annual = AlarmController.annualAlarmIDs(timerID: id, around: Date())
        #expect(AlarmController.isDerivedAlarm(phase, of: id))
        #expect(AlarmController.isDerivedAlarm(AlarmController.tvBackupID(for: id), of: id))
        #expect(annual.allSatisfy { AlarmController.isDerivedAlarm($0, of: id) })
        #expect(!AlarmController.isDerivedAlarm(phase, of: other))
        #expect(!AlarmController.isDerivedAlarm(UUID(), of: id))
        let started = Date()
        for _ in 0..<100 { _ = AlarmController.isDerivedAlarm(UUID(), of: id) }
        let perCall = Date().timeIntervalSince(started) / 100
        print("F13 isDerivedAlarm cached: \(perCall * 1000) ms per call")
        #expect(perCall < 0.001)
    }

    /// Ext F6: a widget tap focuses that timer for an hour, then the widget picks the
    /// soonest again; a focus saved by an older build (no time) has expired.
    @Test func widgetFocusLapsesAfterAnHour() {
        let now = Date()
        let setAt = now.timeIntervalSince1970
        #expect(TimerStore.focus("t", setAt: setAt - 60, now: now) == "t")
        #expect(TimerStore.focus("t", setAt: setAt - TimerStore.widgetFocusHolds - 1, now: now) == nil)
        #expect(TimerStore.focus("t", setAt: nil, now: now) == nil)
        #expect(TimerStore.focus(nil, setAt: setAt, now: now) == nil)
    }

    /// Ext F2: a sequence scheduled days out shows its start time, so its widget reloads
    /// only after its last entry, never hourly.
    @Test func aScheduledSequenceWidgetDoesNotReloadHourly() {
        let now = Date()
        let pending = TimerPayload.composeSequence(phases: [SequencePhase(label: "Run", duration: 1800)],
                                                   loopCount: 1, startDate: now.addingTimeInterval(3 * 86400))
        let snapshots = TimerWidgetSnapshot.timeline(payload: pending, at: now)
        #expect(snapshots.first?.status == .scheduled)
        let reload = TimerWidgetSnapshot.reloadDate(for: snapshots)
        #expect(reload == snapshots.last!.date.addingTimeInterval(1))
        #expect(reload.timeIntervalSince(now) > 86400)
    }

    /// Ext F11: Messages re-checks a picked running timer at the Share tap.
    @Test func aPickedTimerThatFinishedIsNotShared() {
        let now = Date()
        let running = TimerPayload(id: "r", label: "r", endDate: now.addingTimeInterval(60), duration: 120)
        let finished = TimerPayload(id: "f", label: "f", endDate: now.addingTimeInterval(-1), duration: 120)
        var paused = finished
        paused.pausedRemaining = 30
        #expect(ComposeRules.canReshare(running, at: now))
        #expect(!ComposeRules.canReshare(finished, at: now))
        #expect(ComposeRules.canReshare(paused, at: now))
        #expect(!ComposeRules.canReshare(nil, at: now))
    }

    /// Core F5: a timer made with an enormous length (Siri/Shortcuts minutes = 1e10)
    /// ends no later than the year 9999, so its link still decodes.
    @Test func anEnormousTimerStaysDecodable() throws {
        let huge = TimerPayload(label: "Huge", duration: 1e10 * 60)
        #expect(huge.endDate == TimerPayload.latestEnd)
        #expect(huge.duration <= TimerPayload.longestInterval)
        let url = huge.url()
        #expect(TimerPayload.from(url: url) != nil)
    }

    /// Core F6: one rolled-over daily countdown projected a minute apart is no change.
    @Test func aRolledOverRepeatProjectedLaterIsNotNews() {
        let now = Date()
        var daily = TimerPayload(id: "d", label: "Daily", endDate: now.addingTimeInterval(-3600), duration: 86400)
        daily.recurrence = AnnualRecurrence(date: now.addingTimeInterval(-3600), frequency: .daily)
        let earlier = daily.advancedRecurrence(at: now)
        let later = daily.advancedRecurrence(at: now.addingTimeInterval(60))
        #expect(abs(earlier.duration - later.duration) >= 1)
        #expect(!CloudSyncController.pulledCopyDiffers(stored: earlier, pulled: later))
        #expect(CloudSyncController.changedFields(from: earlier, to: later, at: now.addingTimeInterval(60)).isEmpty)
        // A plain timer's length still counts.
        var longer = earlier; longer.recurrence = nil
        var plain = earlier; plain.recurrence = nil; plain.duration += 60
        #expect(CloudSyncController.pulledCopyDiffers(stored: longer, pulled: plain))
    }

    /// Core F11: a one-phase sequence shares as "1 phase", not "1 phases".
    @Test func aOnePhaseSequenceSharesAsOnePhase() {
        let one = TimerPayload.composeSequence(phases: [SequencePhase(label: "Run", duration: 60)], loopCount: 1)
        #expect(one.shareSummary == "1 phase · 1 loop")
        let two = TimerPayload.composeSequence(phases: [SequencePhase(label: "A", duration: 60), SequencePhase(label: "B", duration: 60)], loopCount: 3)
        #expect(two.shareSummary == "2 phases · 3 loops")
    }

    /// Core F14: stepping a paused sequence to a phase starts that phase running.
    @Test func materializingAPhaseOfAPausedSequenceRunsIt() {
        let now = Date()
        var paused = TimerPayload.composeSequence(phases: [SequencePhase(label: "A", duration: 600), SequencePhase(label: "B", duration: 300)], loopCount: 1)
        paused = paused.paused(at: now)
        #expect(paused.isPaused)
        let stepped = paused.materializingPhase(globalIndex: 1, startingAt: now)
        #expect(!stepped.isPaused)
        #expect(stepped.label == "B")
        #expect(abs(stepped.endDate.timeIntervalSince(now) - 300) < 1)
    }

    /// Core F4: a finished sequence whose link carries a future end decodes finished.
    @Test func aFinishedSequenceLinkWithAFutureEndDecodesFinished() throws {
        let now = Date()
        var finished = TimerPayload.composeSequence(phases: [SequencePhase(label: "A", duration: 60)], loopCount: 1)
        finished.sequence?.loopIndex = 1
        finished.sequence?.phaseIndex = 0
        finished.endDate = now.addingTimeInterval(500)
        let decoded = try #require(TimerPayload.from(url: finished.url()))
        #expect(decoded.isExpired)
        #expect(decoded.endDate <= Date())
    }

    /// Core F3: a link with a future start must end after it.
    @Test func aScheduledLinkEndingBeforeItsStartIsRejected() {
        var bad = TimerPayload.composeSequence(phases: [SequencePhase(label: "A", duration: 60)], loopCount: 1)
        bad.scheduledStartDate = Date().addingTimeInterval(3600)
        bad.endDate = Date().addingTimeInterval(60)
        #expect(TimerPayload.from(url: bad.url()) == nil)
        bad.endDate = Date().addingTimeInterval(3660)
        #expect(TimerPayload.from(url: bad.url()) != nil)
    }

    /// UI audit B6: the longer VoiceOver Undo window still ends before the removal's
    /// undo-pending mark expires, so a pull in it keeps its change tokens.
    @Test func voiceOverUndoWindowFitsInsideTheUndoPendingMark() {
        #expect(UndoWindow.voiceOverSeconds < CloudLinkStore.undoPendingLifetime)
        #expect(UndoWindow.seconds <= UndoWindow.voiceOverSeconds)
    }

    /// UI audit B1: a phase under a day isn't "0d" in the sequence builder.
    @Test func aPhaseUnderADayShowsItsLength() {
        #expect(TimeFormat.phaseLength(25 * 60) != TimeFormat.daysHours(25 * 60))
        #expect(TimeFormat.phaseLength(25 * 60).contains("25"))
        #expect(TimeFormat.phaseLength(2 * 86400) == TimeFormat.daysHours(2 * 86400))
    }

    /// UI audit B11: the banner hides only on the ringing timer's own detail screen, and
    /// only while it's the one timer ringing.
    @Test func timesUpBannerHidesOnlyOnTheRingingTimersOwnScreen() {
        let now = Date()
        let done = TimerPayload(id: "done", label: "Done", endDate: now.addingTimeInterval(-5), duration: 60)
        let other = TimerPayload(id: "other", label: "Other", endDate: now.addingTimeInterval(-3), duration: 60)
        let running = TimerPayload(id: "run", label: "Run", endDate: now.addingTimeInterval(300), duration: 600)
        _ = (other)
        #expect(ContentView.detailShowsItsOwnStop(shownID: "done", ringingIDs: ["done"], shownFinished: true))
        #expect(!ContentView.detailShowsItsOwnStop(shownID: nil, ringingIDs: ["done"], shownFinished: true))
        #expect(!ContentView.detailShowsItsOwnStop(shownID: "run", ringingIDs: ["done"], shownFinished: false))
        #expect(!ContentView.detailShowsItsOwnStop(shownID: "done", ringingIDs: ["done", "other"], shownFinished: true))
        // Another timer ringing while a finished one's screen is open: the banner stays.
        #expect(!ContentView.detailShowsItsOwnStop(shownID: "done", ringingIDs: ["other"], shownFinished: true))
        // Re-audit HIGH: a sequence ringing on its own screen, already on its next phase:
        // that screen has no Stop, so the banner stays.
        #expect(!ContentView.detailShowsItsOwnStop(shownID: "done", ringingIDs: ["done"], shownFinished: false))
        #expect(ContentView.detailIsOnItsFinish("done", in: [done, running], at: now))
        #expect(!ContentView.detailIsOnItsFinish("run", in: [done, running], at: now))
        let phases = [SequencePhase(label: "Work", duration: 60), SequencePhase(label: "Break", duration: 300)]
        var seq = TimerPayload.composeSequence(phases: phases, loopCount: 1)
        seq.endDate = now.addingTimeInterval(-3)
        #expect(!ContentView.detailIsOnItsFinish(seq.id, in: [seq], at: now))
    }

    /// Glass Room stage 1: a detail pushed under Mine isn't in front while History or
    /// Shared shows, so the banner's Stop must stay up there.
    @Test func onlyMinesPushedDetailCountsAsShown() {
        #expect(ContentView.shownDetailID(tab: .mine, path: ["a", "done"]) == "done")
        #expect(ContentView.shownDetailID(tab: .mine, path: []) == nil)
        #expect(ContentView.shownDetailID(tab: .history, path: ["done"]) == nil)
        #expect(ContentView.shownDetailID(tab: .shared, path: ["done"]) == nil)
        // Stage 2: Shared has its own stack.
        #expect(ContentView.shownDetailID(tab: .shared, path: ["mine"], sharedPath: ["shared"]) == "shared")
        #expect(ContentView.shownDetailID(tab: .mine, path: [], sharedPath: ["shared"]) == nil)
        #expect(ContentView.shownDetailID(tab: .history, path: ["a"], sharedPath: ["b"]) == nil)
    }

    /// Glass Room stage 7: iPad's detail column shows `path.last` whatever the sidebar
    /// picked, so on Shared or History that timer is still the one in front.
    @Test func iPadsDetailColumnCountsOnEveryTab() {
        for tab in [AppTab.mine, .shared, .history] {
            #expect(ContentView.shownDetailID(tab: tab, path: ["done"], regular: true) == "done")
        }
        #expect(ContentView.shownDetailID(tab: .shared, path: [], regular: true) == nil)
    }

    /// Owner, 2026-12-17: typed names stop at 60; a longer existing name is kept and can
    /// only get shorter.
    @Test func typedNamesStopAtSixtyCharacters() {
        let sixty = String(repeating: "a", count: 60)
        #expect(ComposeRules.cappedLabel(sixty + "b", previous: sixty) == sixty)
        #expect(ComposeRules.cappedLabel(String(repeating: "x", count: 80), previous: "") == String(repeating: "x", count: 60))
        let long = String(repeating: "L", count: 100)
        #expect(ComposeRules.cappedLabel(long + "!", previous: long) == long)
        #expect(ComposeRules.cappedLabel(String(long.dropLast()), previous: long) == String(long.dropLast()))
        #expect(ComposeRules.cappedLabel("Pasta", previous: "Past") == "Pasta")
    }

    /// UI audit B5 (owner: the link waits): only a link that would present the offer
    /// waits, only while something else is presented, never over the offer itself.
    @Test func onlyANewTimersLinkWaitsForAnOpenSheet() {
        #expect(ContentView.linkMustWait(offersSheet: true, somethingPresented: true, offerShowing: false))
        #expect(!ContentView.linkMustWait(offersSheet: false, somethingPresented: true, offerShowing: false))
        #expect(!ContentView.linkMustWait(offersSheet: true, somethingPresented: false, offerShowing: false))
        #expect(!ContentView.linkMustWait(offersSheet: true, somethingPresented: true, offerShowing: true))
    }

    /// Core F7: a sequence too long for a link (here 65 phases; `url()` leaves the
    /// phases out) can't be sent as a copy, which would arrive as one plain timer.
    @Test func aSequenceTooLongForALinkIsntOfferedAsACopy() {
        let phase = SequencePhase(label: "Step", duration: 60, alarmEnabled: false, vibrationEnabled: false)
        let fits = TimerPayload.composeSequence(phases: Array(repeating: phase, count: 64), loopCount: 1)
        let tooLong = TimerPayload.composeSequence(phases: Array(repeating: phase, count: 65), loopCount: 1)
        #expect(fits.linkCarriesWholeSequence)
        #expect(!tooLong.linkCarriesWholeSequence)
        #expect(TimerPayload.from(url: tooLong.url())?.sequence == nil)
        #expect(TimerPayload(label: "Tea", duration: 240).linkCarriesWholeSequence)
        // Paused, pending or finished sequences that fit are never "too long".
        var paused = fits; paused.pausedRemaining = 30
        #expect(paused.linkCarriesWholeSequence)
        var finished = fits; finished.sequence?.loopIndex = 1
        #expect(finished.linkCarriesWholeSequence)
        let pending = TimerPayload.composeSequence(phases: [phase], loopCount: 1, startDate: Date().addingTimeInterval(86400))
        #expect(pending.linkCarriesWholeSequence)
    }

    /// Core F7 (owner: the builder stops it): 64 phases within every per-field cap can
    /// still pass the 64 KiB envelope when names are long (JSON escapes `/`); the builder
    /// checks the envelope, and a sequence it allows keeps its phases in a link.
    @Test func theBuilderCatchesASequencePastTheEnvelope() {
        let long = SequencePhase(label: String(repeating: "/", count: 512), duration: 60, alarmEnabled: false, vibrationEnabled: false)
        let big = SequenceInfo(phases: Array(repeating: long, count: 64), loopCount: 1, phaseIndex: 0, loopIndex: 0)
        #expect(TimerSequenceWire.isValid(big))
        #expect(!TimerSequenceWire.fitsInEnvelope(big))
        #expect(TimerSequenceWire.encode(big) == nil)
        let short = SequencePhase(label: "Focus", duration: 60, alarmEnabled: false, vibrationEnabled: false)
        let ok = SequenceInfo(phases: Array(repeating: short, count: 64), loopCount: 99, phaseIndex: 0, loopIndex: 0)
        #expect(TimerSequenceWire.fitsInEnvelope(ok))
        let payload = TimerPayload.composeSequence(phases: ok.phases, loopCount: 99)
        #expect(TimerPayload.from(url: payload.url())?.sequence?.phases.count == 64)
    }

    /// UI audit B21: a repeating countdown names its zone as people read it, not its id.
    @Test func repeatsNameTheirTimeZoneInWords() {
        let english = Locale(identifier: "en_US")
        #expect(TimeZone.displayName(forID: "America/Los_Angeles", locale: english) == "Pacific Time")
        #expect(TimeZone.displayName(forID: "Not/AZone", locale: english) == "Not/AZone")
        let footer = AnnualRecurrence.Frequency.daily.composeFooter(targetDate: Date(), timeZone: TimeZone(identifier: "Asia/Kolkata")!)
        #expect(!footer.contains("Asia/Kolkata"))
    }

    /// Open risk from F7: a sequence past the envelope goes to iCloud without its phases
    /// (`sequenceData` uses the same encoder). The server's copy must never replace the
    /// stored sequence, after a push or in a pull, and such a timer is never uploaded.
    @Test func anUnsendableSequenceIsNeverReplacedByItsFlattenedServerCopy() throws {
        let long = SequencePhase(label: String(repeating: "/", count: 512), duration: 600, alarmEnabled: true, vibrationEnabled: false)
        let local = TimerPayload.composeSequence(phases: Array(repeating: long, count: 64), loopCount: 1)
        let record = CKRecord(recordType: CloudSyncController.recordType, recordID: CKRecord.ID(recordName: local.id))
        CloudSyncController.applyFields(from: local, to: record)
        let server = try #require(CloudSyncController.makePayload(from: record))
        #expect(server.sequence == nil)
        // After this phone's own push: keep the stored copy and its base.
        let plan = CloudSyncController.settlement(pushed: local, stored: local, serverNow: server)
        #expect(!plan.replaceStored)
        #expect(!plan.storeBase)
        // In a pull (this phone's echo, or another device's change to the flat copy).
        #expect(CloudSyncController.pulledCopyLosesSequence(stored: local, pulled: server))
        #expect(!CloudSyncController.canTravel(local))
        // Sequences that fit, and plain timers, are untouched.
        let fits = TimerPayload.composeSequence(phases: [SequencePhase(label: "Focus", duration: 600, alarmEnabled: true, vibrationEnabled: false)], loopCount: 2)
        #expect(CloudSyncController.canTravel(fits))
        #expect(!CloudSyncController.pulledCopyLosesSequence(stored: fits, pulled: server))
        let plain = TimerPayload(label: "Tea", duration: 240)
        #expect(!CloudSyncController.pulledCopyLosesSequence(stored: plain, pulled: plain))
    }
}

/// A value shared with callbacks on other threads (tests).
final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func withLock<R>(_ body: (inout Value) -> R) -> R { lock.lock(); defer { lock.unlock() }; return body(&value) }
}
