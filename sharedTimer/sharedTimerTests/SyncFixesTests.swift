//
//  SyncFixesTests.swift
//  sharedTimerTests
//
//  1.0.11 audit fixes in CloudSyncController: bases are written with the stored copy
//  (when the pull completes, only for what it hands over), a pull skips timers whose
//  push is still in flight, and Stop Sharing keeps the owner's record linked.
//

import AlarmKit
import CloudKit
import Foundation
import Testing
@testable import sharedTimer

@Suite(.serialized)
struct SyncFixesTests {
    @Test func aPullBatchWritesBasesOnlyForTheCopiesItHandsOver() {
        let kept = UUID().uuidString, skipped = UUID().uuidString
        defer {
            CloudSyncController.SyncBase.remove(timerID: kept)
            CloudSyncController.SyncBase.remove(timerID: skipped)
        }
        let batch = CloudSyncController.PullBatch()
        batch.storeBase(CKRecord(recordType: "Timer", recordID: CKRecord.ID(recordName: kept)), timerID: kept)
        batch.storeBase(CKRecord(recordType: "Timer", recordID: CKRecord.ID(recordName: skipped)), timerID: skipped)
        // Nothing is written while the pull is still running.
        #expect(CloudSyncController.SyncBase.load(timerID: kept) == nil)
        batch.commit(basesFor: [kept])
        #expect(CloudSyncController.SyncBase.load(timerID: kept)?.recordID.recordName == kept)
        // A copy the pull dropped (a push in flight, a share left) keeps its old base.
        #expect(CloudSyncController.SyncBase.load(timerID: skipped) == nil)
    }

    @Test func thePushQueueReportsATimerWhosePushIsInFlight() {
        let queue = CloudSyncController.PushQueue()
        let id = UUID().uuidString
        #expect(!queue.isBusy(id))
        var finish: (() -> Void)?
        queue.run(id) { done in finish = done }
        #expect(queue.isBusy(id))
        var secondRan = false
        queue.run(id) { done in secondRan = true; done() }
        #expect(!secondRan)
        finish?()
        #expect(secondRan)
        #expect(!queue.isBusy(id))
    }

    @Test func stopSharingAsOwnerKeepsTheRecordLinkedWithoutTheShare() async {
        let id = UUID().uuidString
        defer { CloudLinkStore.remove(timerID: id); CloudLinkStore.clearLeft(timerID: id) }
        CloudLinkStore.set(CloudLink(timerID: id, recordName: id, zoneName: "SharedTimers",
                                     zoneOwnerName: CKCurrentUserDefaultName, isOwner: true, shareRecordName: "share-\(id)"))
        #expect(CloudLinkStore.get(timerID: id)?.isShared == true)
        CloudSyncController.didStopSharing(timerID: id)
        let link = CloudLinkStore.get(timerID: id)
        #expect(link != nil, "the record stays in the private zone: keep pointing at it")
        #expect(link?.shareRecordName == nil)
        #expect(link?.isShared == false)
        #expect(!CloudLinkStore.hasLeft(timerID: id))
    }

    @Test func stopSharingAsParticipantLeaves() {
        let id = UUID().uuidString
        defer { CloudLinkStore.remove(timerID: id); CloudLinkStore.clearLeft(timerID: id) }
        CloudLinkStore.set(CloudLink(timerID: id, recordName: id, zoneName: "SharedTimers",
                                     zoneOwnerName: "someoneElse", isOwner: false, shareRecordName: nil))
        CloudSyncController.didStopSharing(timerID: id)
        #expect(CloudLinkStore.get(timerID: id) == nil)
        #expect(CloudLinkStore.hasLeft(timerID: id))
    }

    /// A removal with Undo still offered holds the pull's change tokens (2026-12-09
    /// audit): the mark is shared through the App Group, cleared by Undo / the window's
    /// end, and expires by itself if the process dies mid-window.
    @Test func anUndoPendingMarkClearsAndExpires() {
        let id = UUID().uuidString
        defer { CloudLinkStore.setUndoPending(timerID: id, false) }
        let now = Date()
        #expect(!CloudLinkStore.isUndoPending(timerID: id, now: now))
        CloudLinkStore.setUndoPending(timerID: id, true, now: now)
        #expect(CloudLinkStore.isUndoPending(timerID: id, now: now.addingTimeInterval(5)))
        #expect(!CloudLinkStore.isUndoPending(timerID: id, now: now.addingTimeInterval(CloudLinkStore.undoPendingLifetime + 1)))
        CloudLinkStore.setUndoPending(timerID: id, false, now: now)
        #expect(!CloudLinkStore.isUndoPending(timerID: id, now: now))
    }

    /// A timer deleted (link removed) while a pull was running is dropped from that pull
    /// instead of being stored again unlinked (2026-12-09 audit).
    @Test func aPullDropsATimerWhoseLinkWentAwayMeanwhile() {
        let id = UUID().uuidString, unlinked = UUID().uuidString
        defer { CloudLinkStore.remove(timerID: id) }
        CloudLinkStore.set(CloudLink(timerID: id, recordName: id, zoneName: "Timers", zoneOwnerName: CKCurrentUserDefaultName,
                                     isOwner: true, shareRecordName: nil))
        let batch = CloudSyncController.PullBatch()
        batch.noteLinked(id)
        #expect(!batch.lostLink(id))
        // Never linked (another device's synced timer arriving with Sync off, say): kept.
        #expect(!batch.lostLink(unlinked))
        CloudLinkStore.remove(timerID: id)
        #expect(batch.lostLink(id))
    }

    /// The push queue reports a timer busy when its queue starts and idle when it
    /// empties — the shared queue mirrors that into the App Group so pulls in other
    /// processes (the notification service) skip a timer whose push is in flight.
    @Test func thePushQueueReportsBusyChangesOnceAQueueStartsAndEmpties() {
        let id = UUID().uuidString
        var changes: [Bool] = []
        let queue = CloudSyncController.PushQueue(onBusyChange: { changedID, busy in
            if changedID == id { changes.append(busy) }
        })
        var finishFirst: (() -> Void)?, finishSecond: (() -> Void)?
        queue.run(id) { finishFirst = $0 }
        queue.run(id) { finishSecond = $0 }
        #expect(changes == [true])
        finishFirst?()
        #expect(changes == [true])
        finishSecond?()
        #expect(changes == [true, false])
    }

    /// Push-in-flight and accept-in-flight marks are shared through the App Group and
    /// expire on their own (a process that died mid-push must not block pulls forever).
    @Test func inFlightMarksClearAndExpire() {
        let id = UUID().uuidString
        defer {
            CloudLinkStore.setPushInFlight(timerID: id, false)
            CloudLinkStore.setAcceptInFlight(timerID: id, false)
        }
        let now = Date()
        CloudLinkStore.setPushInFlight(timerID: id, true, now: now)
        CloudLinkStore.setAcceptInFlight(timerID: id, true, now: now)
        #expect(CloudLinkStore.isPushInFlight(timerID: id, now: now))
        #expect(CloudLinkStore.isAcceptInFlight(timerID: id, now: now))
        #expect(!CloudLinkStore.isPushInFlight(timerID: id, now: now.addingTimeInterval(CloudLinkStore.pushInFlightLifetime + 1)))
        #expect(!CloudLinkStore.isAcceptInFlight(timerID: id, now: now.addingTimeInterval(CloudLinkStore.acceptInFlightLifetime + 1)))
        CloudLinkStore.setPushInFlight(timerID: id, false, now: now)
        #expect(!CloudLinkStore.isPushInFlight(timerID: id, now: now))
        // Separate marks: clearing one leaves the other.
        #expect(CloudLinkStore.isAcceptInFlight(timerID: id, now: now))
    }

    /// The notification service's "is this news" test must not read this phone's own
    /// change, echoed back from CloudKit, as a change (a loud banner and a re-planned
    /// notification every time). Each kind of timer through a real record round trip.
    @Test func aRecordRoundTripIsNotAPulledChange() throws {
        let now = Date()
        var paused = TimerPayload.compose(label: "Tea", kind: .timer, minutes: 4, targetDate: now).paused(at: now.addingTimeInterval(30))
        paused.updatedAt = now
        let yearly = TimerPayload.composeAnnual(label: "Birthday", targetDate: now.addingTimeInterval(86_400 * 40), frequency: .yearly, at: now)
        let daily = TimerPayload.composeAnnual(label: "Stretch", targetDate: now.addingTimeInterval(3_600), frequency: .daily, alarmEnabled: false, at: now)
        let sequence = TimerPayload.composeSequence(phases: [
            SequencePhase(label: "Work", kind: .timer, duration: 1_500, alarmEnabled: true, vibrationEnabled: true),
            SequencePhase(label: "Break", kind: .timer, duration: 300, alarmEnabled: false, vibrationEnabled: false),
        ], loopCount: 3)
        let scheduled = TimerPayload.composeSequence(phases: [
            SequencePhase(label: "Run", kind: .timer, duration: 600, alarmEnabled: true, vibrationEnabled: false),
        ], loopCount: 1, startDate: now.addingTimeInterval(7_200))
        for payload in [paused, yearly, daily, sequence, scheduled] {
            let record = CKRecord(recordType: "Timer", recordID: CKRecord.ID(recordName: payload.id))
            CloudSyncController.applyFields(from: payload, to: record)
            let echoed = try #require(CloudSyncController.makePayload(from: record))
            #expect(!CloudSyncController.pulledCopyDiffers(stored: payload.advancedSequence(), pulled: echoed), "\(payload.label)")
        }
        // A toggle flipped is news, even with the same stamp.
        var flipped = paused
        flipped.vibrationEnabled.toggle()
        #expect(CloudSyncController.pulledCopyDiffers(stored: paused, pulled: flipped))
    }

    /// The custom card runs only when AlarmKit won't: both toggles off, or AlarmKit
    /// denied — never while its permission is still to be asked (the prompt runs inside
    /// the queued reschedule; a card started first would double up after Allow).
    @Test func theCustomCardRunsOnlyWhenAlarmKitWont() {
        #expect(AlarmController.usesCustomCard(ownsAlert: false, authorization: .authorized))
        #expect(!AlarmController.usesCustomCard(ownsAlert: true, authorization: .authorized))
        #expect(!AlarmController.usesCustomCard(ownsAlert: true, authorization: .notDetermined))
        #expect(AlarmController.usesCustomCard(ownsAlert: true, authorization: .denied))
    }
}
