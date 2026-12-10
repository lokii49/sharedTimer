//
//  ShareInvitesTests.swift
//  sharedTimerTests
//
//  The People list (ShareInvites.reconcile): pure, from members + requesters + this
//  phone's memory. The CloudKit calls themselves ran against real iCloud through the
//  TwoDeviceClashTests invite-* roles.
//

import Foundation
import Testing
@testable import sharedTimer

struct ShareInvitesTests {
    typealias Member = ShareInvites.Member

    private let owner = Member(id: "own", isOwner: true, status: .accepted, access: .canChange, name: "Lokesh")

    @Test func ownerFirstThenMembersInOrderWithTypedNames() {
        var memory = ShareInvites.Memory()
        memory.labels["g"] = "Grandma"
        let result = ShareInvites.reconcile(
            members: [Member(id: "s", isOwner: false, status: .accepted, access: .viewOnly, name: "Sam"),
                      owner,
                      Member(id: "g", isOwner: false, status: .pending, access: .viewOnly, name: nil)],
            requesters: [], memory: memory)
        #expect(result.people.map(\.id) == ["own", "s", "g"])
        #expect(result.people.map(\.status) == [.owner, .opened, .notOpened])
        #expect(result.people[2].displayName == "Grandma")
        #expect(result.people[1].access == .viewOnly)
        #expect(result.toRevoke.isEmpty)
        #expect(result.memory.joined["s"] == "Sam")
    }

    @Test func aMemberWhoLeftShowsAsRemovedAndTheirInviteIsCancelled() {
        // Seen joined once…
        let first = ShareInvites.reconcile(
            members: [owner, Member(id: "s", isOwner: false, status: .accepted, access: .viewOnly, name: nil)],
            requesters: [], memory: { var m = ShareInvites.Memory(); m.labels["s"] = "Sam"; return m }())
        #expect(first.memory.joined["s"] == "Sam")
        // …then iCloud shows the same slot unused again: they removed it.
        let second = ShareInvites.reconcile(
            members: [owner, Member(id: "s", isOwner: false, status: .pending, access: .viewOnly, name: nil)],
            requesters: [], memory: first.memory)
        #expect(second.toRevoke == ["s"])
        #expect(second.people.map(\.status) == [.owner, .removed])
        #expect(second.people[1].displayName == "Sam")
        // After the cancel lands the slot is gone, and "Removed it" stays until cleared.
        let third = ShareInvites.reconcile(members: [owner], requesters: [], memory: second.memory)
        #expect(third.people.map(\.status) == [.owner, .removed])
        #expect(third.toRevoke.isEmpty)
        #expect(third.memory.labels["s"] == "Sam")
    }

    @Test func aCancelThatDidNotLandIsTriedAgain() {
        var memory = ShareInvites.Memory()
        memory.removed["s"] = "Sam"
        let result = ShareInvites.reconcile(
            members: [owner, Member(id: "s", isOwner: false, status: .pending, access: .viewOnly, name: nil)],
            requesters: [], memory: memory)
        #expect(result.toRevoke == ["s"])
        #expect(result.people.filter { $0.id == "s" }.map(\.status) == [.removed])
    }

    @Test func someoneTheOwnerRemovedIsSimplyGone() {
        var memory = ShareInvites.Memory()
        memory.joined["a"] = "Alex"
        memory.labels["a"] = "Alex"
        let result = ShareInvites.reconcile(members: [owner], requesters: [], memory: memory)
        #expect(result.people.map(\.id) == ["own"])
        #expect(result.memory.joined.isEmpty)
        #expect(result.memory.labels.isEmpty)
    }

    @Test func peopleAskingToJoinComeLastWithTheirIDs() {
        let result = ShareInvites.reconcile(members: [owner],
                                            requesters: [ShareInvites.Requester(id: "rec-1", name: "Alex")],
                                            memory: ShareInvites.Memory())
        #expect(result.people.last?.status == .asked)
        #expect(result.people.last?.requesterID == "rec-1")
        #expect(result.people.last?.displayName == "Alex")
        #expect(result.people.first?.requesterID == nil)
    }

    @Test func theirICloudNameWinsOverTheTypedOne() {
        var memory = ShareInvites.Memory()
        memory.labels["g"] = "Grandma"
        let result = ShareInvites.reconcile(
            members: [owner, Member(id: "g", isOwner: false, status: .accepted, access: .canChange, name: "Rita Rao")],
            requesters: [], memory: memory)
        #expect(result.people[1].displayName == "Rita Rao")
        #expect(result.memory.lastAccess["g"] == "change")
    }

    @Test func anUnknownStatusNeverCancelsAnInvite() {
        var memory = ShareInvites.Memory()
        memory.joined["s"] = "Sam"
        let result = ShareInvites.reconcile(
            members: [owner, Member(id: "s", isOwner: false, status: .unknown, access: .viewOnly, name: nil),
                      Member(id: "n", isOwner: false, status: .unknown, access: .canChange, name: nil)],
            requesters: [], memory: memory)
        #expect(result.toRevoke.isEmpty)
        #expect(result.people.map(\.status) == [.owner, .opened, .notOpened])
        #expect(result.people[1].displayName == "Sam")
        #expect(result.memory.joined["s"] == "Sam")
    }

    @Test func aRemovedSlotIsCancelledAndShownOnlyIfTheyHadJoined() {
        var memory = ShareInvites.Memory()
        memory.joined["s"] = "Sam"
        let result = ShareInvites.reconcile(
            members: [owner, Member(id: "s", isOwner: false, status: .removed, access: .viewOnly, name: nil),
                      Member(id: "x", isOwner: false, status: .removed, access: .viewOnly, name: nil)],
            requesters: [], memory: memory)
        #expect(Set(result.toRevoke) == ["s", "x"])
        #expect(result.people.map(\.id) == ["own", "s"])
        #expect(result.people[1].status == .removed)
    }

    @Test func withTimeoutReturnsTheValueOrNil() async {
        let quick = await ShareInvites.withTimeout(2) { 7 }
        #expect(quick == 7)
        let slow = await ShareInvites.withTimeout(0.05) { () async -> Int in
            try? await Task.sleep(for: .seconds(1))
            return 7
        }
        #expect(slow == nil)
    }

    @Test func aRequestThatIsGoneMayBeAnnouncedAgain() {
        var memory = ShareInvites.Memory()
        memory.announced = ["r1", "r2"]
        let result = ShareInvites.reconcile(members: [owner], requesters: [ShareInvites.Requester(id: "r2", name: nil)], memory: memory)
        #expect(result.memory.announced == ["r2"])
    }

    @Test func someoneLetInAgainIsNotAlsoListedAsRemoved() {
        var memory = ShareInvites.Memory()
        memory.removed["old"] = "Sam"
        let result = ShareInvites.reconcile(
            members: [owner, Member(id: "new", isOwner: false, status: .accepted, access: .viewOnly, name: "Sam")],
            requesters: [], memory: memory)
        #expect(result.people.map(\.status) == [.owner, .opened])
        #expect(result.memory.removed.isEmpty)
    }

    @Test func memoryDecodesWithFieldsMissing() throws {
        let memory = try JSONDecoder().decode(ShareInvites.Memory.self, from: Data(#"{"labels":{"a":"Sam"}}"#.utf8))
        #expect(memory.labels == ["a": "Sam"])
        #expect(memory.joined.isEmpty && memory.removed.isEmpty && memory.lastAccess.isEmpty)
    }

    @Test func memoryStoreKeepsEachTimerApartAndForgets() throws {
        let saved = ShareInvites.MemoryStore.defaults
        let suite = "share-invites-tests-\(UUID().uuidString)"
        ShareInvites.MemoryStore.defaults = UserDefaults(suiteName: suite)
        defer {
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
            ShareInvites.MemoryStore.defaults = saved
        }
        ShareInvites.MemoryStore.update("t1") { $0.removed["s"] = "Sam" }
        ShareInvites.MemoryStore.update("t2") { $0.labels["g"] = "Grandma" }
        #expect(ShareInvites.MemoryStore.get("t1").removed == ["s": "Sam"])
        #expect(ShareInvites.MemoryStore.get("t2").labels == ["g": "Grandma"])
        ShareInvites.forgetRemoved("s", in: "t1")
        #expect(ShareInvites.MemoryStore.get("t1") == ShareInvites.Memory())
    }

    /// The owner's phone missed both the join and the Remove Me: the slot is pending
    /// again but carries the person's identity, so it's cancelled all the same.
    @Test func aClaimedPendingSlotIsTreatedAsLeftWithoutMemory() {
        var memory = ShareInviteMemory()
        memory.labels["s"] = "For Sam"
        let result = ShareInvites.reconcile(
            members: [owner, Member(id: "s", isOwner: false, status: .pending, access: .viewOnly, name: nil, claimed: true),
                      Member(id: "u", isOwner: false, status: .pending, access: .viewOnly, name: nil)],
            requesters: [], memory: memory)
        #expect(result.toRevoke == ["s"])
        #expect(result.memory.removed["s"] == "For Sam")
        #expect(result.people.contains { $0.id == "s" && $0.status == .removed })
        #expect(result.people.contains { $0.id == "u" && $0.status == .notOpened })
    }

    /// Someone let in after asking carries their identity before they join (they were
    /// added by lookup): it's "let in, not joined yet", never "joined and left".
    @Test func anApprovedRequesterWaitingToJoinIsNeverCancelled() {
        let waiting = Member(id: "r", isOwner: false, status: .pending, access: .viewOnly, name: "Rita", claimed: true, approved: true)
        let result = ShareInvites.reconcile(members: [owner, waiting], requesters: [], memory: ShareInviteMemory())
        #expect(result.toRevoke.isEmpty)
        #expect(result.memory.removed.isEmpty)
        #expect(result.people.contains { $0.id == "r" && $0.status == .letIn && $0.name == "Rita" && $0.access == .viewOnly })

        // Joined: an ordinary member.
        let joined = Member(id: "r", isOwner: false, status: .accepted, access: .viewOnly, name: "Rita", claimed: true, approved: true)
        let afterJoin = ShareInvites.reconcile(members: [owner, joined], requesters: [], memory: result.memory)
        #expect(afterJoin.people.contains { $0.id == "r" && $0.status == .opened })

        // Joined, then Remove Me (pending again), seen by this phone: they left.
        let left = ShareInvites.reconcile(members: [owner, waiting], requesters: [], memory: afterJoin.memory)
        #expect(left.toRevoke == ["r"])
        #expect(left.people.contains { $0.id == "r" && $0.status == .removed })
    }


    /// A request heard by a process that ends before announcing it must still be there
    /// for the next one (the pull already saved its change token).
    @Test func heardRequestsPersistUntilAnnouncedOnce() throws {
        let saved = ShareInviteMemoryStore.defaults
        let suite = "ShareInvitesTests.heard.\(UUID().uuidString)"
        ShareInviteMemoryStore.defaults = UserDefaults(suiteName: suite)
        defer { UserDefaults().removePersistentDomain(forName: suite); ShareInviteMemoryStore.defaults = saved }
        let a = CloudSyncController.AccessRequestAnnouncement(timerID: "t1", label: "Homework", requesterID: "r1", name: "Alex")
        let b = CloudSyncController.AccessRequestAnnouncement(timerID: "t2", label: "Piano", requesterID: "r1", name: "Alex")
        CloudSyncController.rememberHeard([a])
        CloudSyncController.rememberHeard([a, b])
        // Stored, not in memory: read straight from the defaults.
        #expect(ShareInviteMemoryStore.defaults?.data(forKey: "heardAccessRequests.v1") != nil)
        #expect(CloudSyncController.takeAccessRequestAnnouncements(limit: 1) == [a])
        #expect(CloudSyncController.takeAccessRequestAnnouncements() == [b])
        #expect(CloudSyncController.takeAccessRequestAnnouncements().isEmpty)
        #expect(ShareInviteMemoryStore.get("t1").announced == ["r1"])
        #expect(ShareInviteMemoryStore.get("t2").announced == ["r1"])
    }

}
