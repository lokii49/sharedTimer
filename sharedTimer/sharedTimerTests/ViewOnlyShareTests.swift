//
//  ViewOnlyShareTests.swift
//  sharedTimerTests
//
//  The share sheet's "Who can change it" choice: what `prepareShare` does for each
//  state of a timer's iCloud share. The CloudKit calls themselves need real iCloud.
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
