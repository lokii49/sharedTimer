//
//  SyncFixesTests.swift
//  sharedTimerTests
//
//  1.0.11 audit fixes in CloudSyncController: bases are written with the stored copy
//  (when the pull completes, only for what it hands over), a pull skips timers whose
//  push is still in flight, and Stop Sharing keeps the owner's record linked.
//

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
}
