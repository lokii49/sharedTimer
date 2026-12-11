//
//  ViewOnlyShareTests.swift
//  sharedTimerTests
//
//  View-only sharing. `ViewOnlyShareTests` covers `shareAction`, which only the test-only
//  `prepareShare` uses (the two-phone TwoDeviceClashTests roles; 1.0.11-style shares).
//  `ShippedViewOnlyTests` covers what the app runs: per-person invites' rights, an older
//  share's view-only mark, and a participant's permission change. The CloudKit calls
//  themselves need real iCloud.
//

import CloudKit
import Foundation
import Testing
@testable import sharedTimer

struct ViewOnlyShareTests {
    private func link(owner: Bool) -> CloudLink {
        CloudLink(timerID: "t", recordName: "t", zoneName: "SharedTimers",
                  zoneOwnerName: owner ? CKCurrentUserDefaultName : "someone", isOwner: owner, shareRecordName: nil)
    }

    @Test func aNewTimerIsCreatedWithTheChosenAccessInOneSave() {
        #expect(CloudSyncController.shareAction(link: nil, hasShare: false, current: nil, requested: .viewOnly) == .create(.viewOnly))
        #expect(CloudSyncController.shareAction(link: nil, hasShare: false, current: nil, requested: nil) == .create(.canChange))
    }

    @Test func anOwnSyncedTimerGetsAShareWithTheChosenAccess() {
        #expect(CloudSyncController.shareAction(link: link(owner: true), hasShare: false, current: nil, requested: .viewOnly) == .attach(.viewOnly))
        #expect(CloudSyncController.shareAction(link: link(owner: false), hasShare: false, current: nil, requested: nil) == .refuse)
    }

    /// Opening the sheet asks for nothing, so an existing view-only share stays view only
    /// instead of being flipped back to the default.
    @Test func openingTheSheetNeverChangesAnExistingShare() {
        #expect(CloudSyncController.shareAction(link: link(owner: true), hasShare: true, current: .viewOnly, requested: nil) == .keep)
        #expect(CloudSyncController.shareAction(link: link(owner: true), hasShare: true, current: .canChange, requested: .canChange) == .keep)
    }

    @Test func onlyTheOwnerCanSwitchWhoCanChangeIt() {
        #expect(CloudSyncController.shareAction(link: link(owner: true), hasShare: true, current: .canChange, requested: .viewOnly) == .change(to: .viewOnly))
        #expect(CloudSyncController.shareAction(link: link(owner: true), hasShare: true, current: nil, requested: .canChange) == .change(to: .canChange))
        #expect(CloudSyncController.shareAction(link: link(owner: false), hasShare: true, current: .canChange, requested: .viewOnly) == .refuse)
        #expect(CloudSyncController.shareAction(link: link(owner: false), hasShare: true, current: .viewOnly, requested: nil) == .keep)
    }

    @Test func accessMapsToTheSharePermission() {
        #expect(CloudSyncController.ShareAccess.viewOnly.permission == .readOnly)
        #expect(CloudSyncController.ShareAccess.canChange.permission == .readWrite)
        #expect(CloudSyncController.ShareAccess(.readOnly) == .viewOnly)
        #expect(CloudSyncController.ShareAccess(.none) == nil)
    }
}

/// The App Group mark the share sheet falls back on when iCloud doesn't answer.
@Suite(.serialized)
struct ShareViewOnlyMarkTests {
    @Test func theViewOnlyMarkClearsWithTheLink() {
        let id = "view-only-mark-\(UUID().uuidString)"
        CloudLinkStore.setShareViewOnly(true, timerID: id)
        #expect(CloudLinkStore.isShareViewOnly(timerID: id))
        CloudLinkStore.remove(timerID: id)
        #expect(!CloudLinkStore.isShareViewOnly(timerID: id))
    }

    @Test func stopSharingClearsTheViewOnlyMark() {
        let id = "view-only-stop-\(UUID().uuidString)"
        CloudLinkStore.set(CloudLink(timerID: id, recordName: id, zoneName: "SharedTimers", zoneOwnerName: CKCurrentUserDefaultName,
                                     isOwner: true, shareRecordName: "share"))
        CloudLinkStore.setShareViewOnly(true, timerID: id)
        CloudSyncController.didStopSharing(timerID: id)
        #expect(!CloudLinkStore.isShareViewOnly(timerID: id))
        CloudLinkStore.remove(timerID: id)
    }
}

/// The view-only paths the app ships (B16): what the People list reads from a share, and
/// what a participant's permission change does on this phone. CKShares built locally.
@Suite(.serialized)
struct ShippedViewOnlyTests {
    private func share(timerID: String) -> CKShare {
        CKShare(rootRecord: CKRecord(recordType: "Timer", recordID: CKRecord.ID(
            recordName: timerID, zoneID: CKRecordZone.ID(zoneName: "SharedTimers", ownerName: CKCurrentUserDefaultName))))
    }

    @Test func eachInviteCarriesItsOwnRights() {
        let share = share(timerID: "rights-\(UUID().uuidString)")
        let viewer = CKShare.Participant.oneTimeURLParticipant(), changer = CKShare.Participant.oneTimeURLParticipant()
        viewer.permission = CloudSyncController.ShareAccess.viewOnly.permission
        changer.permission = CloudSyncController.ShareAccess.canChange.permission
        share.addParticipant(viewer)
        share.addParticipant(changer)
        let members = ShareInvites.members(of: share)
        #expect(members.first { $0.id == viewer.participantID }?.access == .viewOnly)
        #expect(members.first { $0.id == changer.participantID }?.access == .canChange)
        // Unopened invites: pending, carrying nobody's identity (never "joined and left").
        #expect(members.filter { !$0.isOwner }.allSatisfy { $0.status == .pending && !$0.claimed })
    }

    /// An older "everyone on the link" share that's view only: People says so, and the
    /// offline fallback remembers it (`isShareViewOnly`).
    @Test func anOlderViewOnlyShareIsShownAndRemembered() async {
        let id = "everyone-\(UUID().uuidString)"
        let share = share(timerID: id)
        share.publicPermission = .readOnly
        defer { CloudLinkStore.remove(timerID: id) }
        let mode = await ShareInvites.mode(of: share, timerID: id)
        #expect(mode == .everyone(access: .viewOnly, joined: 0, url: nil))
        #expect(CloudLinkStore.isShareViewOnly(timerID: id))

        share.publicPermission = .readWrite
        #expect(await ShareInvites.mode(of: share, timerID: id) == .everyone(access: .canChange, joined: 0, url: nil))
        #expect(!CloudLinkStore.isShareViewOnly(timerID: id))
    }

    /// The owner switched this phone to view only (the share record in a pull): the
    /// timer turns read-only here, and back.
    @Test func aPermissionChangeReachesTheTimer() {
        let id = "perm-\(UUID().uuidString)", shareName = "share-\(UUID().uuidString)"
        CloudLinkStore.set(CloudLink(timerID: id, recordName: id, zoneName: "SharedTimers", zoneOwnerName: "someone",
                                     isOwner: false, shareRecordName: shareName))
        defer { CloudLinkStore.remove(timerID: id) }
        CloudSyncController.applyPermission(.readOnly, shareRecordName: shareName)
        #expect(TimerStore.isReadOnly(id: id))
        CloudSyncController.applyPermission(.readWrite, shareRecordName: shareName)
        #expect(!TimerStore.isReadOnly(id: id))
        // Another share's change leaves it alone.
        CloudSyncController.applyPermission(.readOnly, shareRecordName: "other")
        #expect(!TimerStore.isReadOnly(id: id))
    }
}
