//
//  ShareInvitesTests.swift
//  sharedTimerTests
//
//  The People list (ShareInvites.reconcile): pure, from members + requesters + this
//  phone's memory. The CloudKit calls themselves ran against real iCloud through the
//  TwoDeviceClashTests invite-* roles.
//

import CloudKit
import Foundation
import Testing
@testable import sharedTimer

struct ShareInvitesTests {
    typealias Member = ShareInvites.Member

    private let owner = Member(id: "own", isOwner: true, status: .accepted, access: .canChange, name: "Jordan")

    /// People's owner row: iCloud's name for the owner when the share gives it, else the
    /// one it last gave (iCloud leaves it out at times, and there's no share before the
    /// first invite), else the typed display name, else plain "You".
    @Test func theOwnerRowFallsBackToTheLastICloudNameThenTheTypedOne() {
        #expect(ShareInvites.ownerShownName(live: "Alex", remembered: "Old", typed: "Sam") == "Alex")
        #expect(ShareInvites.ownerShownName(live: nil, remembered: "Alex", typed: "Sam") == "Alex")
        #expect(ShareInvites.ownerShownName(live: " ", remembered: nil, typed: "Sam") == "Sam")
        #expect(ShareInvites.ownerShownName(live: nil, remembered: nil, typed: nil) == nil)
    }

    /// The name is remembered for this account only: blank names are ignored and an
    /// iCloud account change forgets it.
    @Test func theOwnICloudNameIsRememberedAndForgotten() {
        let saved = ShareInvites.OwnICloudName.defaults
        let suite = "own-name-\(UUID().uuidString)"
        ShareInvites.OwnICloudName.defaults = UserDefaults(suiteName: suite)
        defer {
            UserDefaults().removePersistentDomain(forName: suite)
            ShareInvites.OwnICloudName.defaults = saved
        }
        #expect(ShareInvites.OwnICloudName.get() == nil)
        ShareInvites.OwnICloudName.remember("Alex")
        ShareInvites.OwnICloudName.remember(nil)
        ShareInvites.OwnICloudName.remember("  ")
        #expect(ShareInvites.OwnICloudName.get() == "Alex")
        ShareInvites.OwnICloudName.forget()
        #expect(ShareInvites.OwnICloudName.get() == nil)
    }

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

    /// B5: a slot that left keeps its "Removed it" name when its cancel hasn't landed by
    /// the next reconcile (iCloud gives no name for it by then).
    @Test func aRemovedNameSurvivesASecondReconcile() {
        let first = ShareInvites.reconcile(
            members: [owner, Member(id: "s", isOwner: false, status: .accepted, access: .viewOnly, name: "Sam")],
            requesters: [], memory: ShareInviteMemory())
        let left = Member(id: "s", isOwner: false, status: .pending, access: .viewOnly, name: nil, claimed: true)
        let second = ShareInvites.reconcile(members: [owner, left], requesters: [], memory: first.memory)
        #expect(second.memory.removed["s"] == "Sam")
        let third = ShareInvites.reconcile(members: [owner, left], requesters: [], memory: second.memory)
        #expect(third.toRevoke == ["s"])
        #expect(third.memory.removed["s"] == "Sam")
        #expect(third.people.contains { $0.id == "s" && $0.status == .removed && $0.displayName == "Sam" })
    }

    /// B6: an invite made but not in the share yet (its save timed out, or a pull read
    /// the share first) keeps the name typed for it; one that never lands is forgotten.
    @Test func anInviteStillOnItsWayKeepsItsName() {
        let now = Date()
        var memory = ShareInviteMemory()
        memory.labels["new"] = "Grandma"
        memory.lastAccess["new"] = "change"
        memory.pendingInvites["new"] = now.addingTimeInterval(-30).timeIntervalSince1970
        let early = ShareInvites.reconcile(members: [owner], requesters: [], memory: memory)
        #expect(early.memory.labels["new"] == "Grandma")
        #expect(early.memory.lastAccess["new"] == "change")
        // It lands: shown with its name, and no longer waited for.
        let landed = ShareInvites.reconcile(
            members: [owner, Member(id: "new", isOwner: false, status: .pending, access: .canChange, name: nil)],
            requesters: [], memory: early.memory)
        #expect(landed.people.contains { $0.id == "new" && $0.status == .notOpened && $0.displayName == "Grandma" })
        #expect(landed.memory.pendingInvites.isEmpty)
        // One that never landed is dropped after a while.
        var stale = memory
        stale.pendingInvites["new"] = now.addingTimeInterval(-2 * 3600).timeIntervalSince1970
        let gone = ShareInvites.reconcile(members: [owner], requesters: [], memory: stale)
        #expect(gone.memory.labels["new"] == nil)
        #expect(gone.memory.pendingInvites.isEmpty)
    }

    /// B2: a request this phone sent is settled only by joining the share (a participant
    /// link). With Sync with iCloud on, a copy added before iCloud answered was uploaded
    /// as this person's own timer, and that owner link dropped the request.
    @Test func aRequestIsSettledOnlyByJoiningTheShare() {
        func link(owner: Bool) -> CloudLink {
            CloudLink(timerID: "t", recordName: "t", zoneName: "SharedTimers", zoneOwnerName: owner ? "__defaultOwner__" : "someone",
                      isOwner: owner, shareRecordName: owner ? nil : "share")
        }
        #expect(ContentView.accessRequestSettled(link: link(owner: false), stored: true))
        #expect(!ContentView.accessRequestSettled(link: link(owner: true), stored: true))
        #expect(!ContentView.accessRequestSettled(link: link(owner: false), stored: false))
        #expect(!ContentView.accessRequestSettled(link: nil, stored: true))
    }

    /// B2: Ask to Join drops only a copy this open added, once Add closed the sheet.
    @Test func askToJoinDropsOnlyTheCopyThisOpenAdded() {
        #expect(ContentView.dropsCopyBeforeAskToJoin(addedThisOpen: true, stillOffered: false, link: nil, stored: true))
        #expect(!ContentView.dropsCopyBeforeAskToJoin(addedThisOpen: false, stillOffered: false, link: nil, stored: true))
        #expect(!ContentView.dropsCopyBeforeAskToJoin(addedThisOpen: true, stillOffered: true, link: nil, stored: true))
        let joined = CloudLink(timerID: "t", recordName: "t", zoneName: "SharedTimers", zoneOwnerName: "someone", isOwner: false, shareRecordName: "s")
        #expect(!ContentView.dropsCopyBeforeAskToJoin(addedThisOpen: true, stillOffered: false, link: joined, stored: true))
    }

    /// B4: the cancel of a leaver's invite is tried again on a fresh read when the save is
    /// refused (someone else saved the share in between).
    @Test func aLeaversCancelIsRetriedAfterAConflict() async {
        let record = CKRecord(recordType: "Timer", recordID: CKRecord.ID(recordName: "revoke-\(UUID().uuidString)",
                                                                        zoneID: CKRecordZone.ID(zoneName: "SharedTimers", ownerName: CKCurrentUserDefaultName)))
        let share = CKShare(rootRecord: record)
        let leaver = CKShare.Participant.oneTimeURLParticipant(), stays = CKShare.Participant.oneTimeURLParticipant()
        share.addParticipant(leaver)
        share.addParticipant(stays)
        var saves = 0, refetches = 0
        let ok = await ShareInvites.revoke([leaver.participantID], in: share, save: { saved in
            saves += 1
            return saves == 1 ? nil : saved
        }, refetch: {
            refetches += 1
            // The server's copy: the leaver is still on it.
            share.addParticipant(leaver)
            return share
        })
        #expect(ok)
        #expect(saves == 2 && refetches == 1)
        #expect(!share.participants.contains { $0.participantID == leaver.participantID })
        #expect(share.participants.contains { $0.participantID == stays.participantID })

        // Twice refused: given up (the next reconcile tries again).
        share.addParticipant(leaver)
        let refused = await ShareInvites.revoke([leaver.participantID], in: share, save: { _ in nil }, refetch: {
            share.addParticipant(leaver)
            return share
        })
        #expect(!refused)
    }

    /// B9: Try Again after a timeout waits for the invite on its way instead of making a
    /// second one; a new one only once the first failed without landing.
    @Test func tryAgainWaitsForTheInviteOnItsWay() async {
        final class Counter: @unchecked Sendable {
            private let lock = NSLock(); private var n = 0
            func next() -> Int { lock.withLock { n += 1; return n } }
            var count: Int { lock.withLock { n } }
        }
        let made = Counter()
        let url = URL(string: "https://www.icloud.com/share/one")!
        func start() -> ShareInvites.InviteAttempt {
            _ = made.next()
            return ShareInvites.InviteAttempt(participantID: "p\(made.count)") {
                try? await Task.sleep(for: .milliseconds(400))
                return .link(url, participantID: "p1")
            }
        }
        let first = await ShareInvites.sendInvite(retrying: nil, timeout: 0.05, lookup: { _ in .used }, start: start)
        guard case .timedOut = first.outcome else { Issue.record("expected a timeout"); return }
        #expect(first.pending != nil)
        let again = await ShareInvites.sendInvite(retrying: first.pending, timeout: 5, lookup: { _ in .used }, start: start)
        #expect(again.outcome == .link(url, participantID: "p1"))
        #expect(again.pending == nil)
        #expect(made.count == 1)

        // Failed (and not found by its id): a fresh invite.
        let failing = ShareInvites.InviteAttempt(participantID: "f") { .failed }
        let fresh = await ShareInvites.sendInvite(retrying: failing, timeout: 5, lookup: { _ in .used }, start: start)
        #expect(fresh.outcome == .link(url, participantID: "p1"))
        #expect(made.count == 2)
        // Failed but there after all: its link, no new invite.
        let landed = await ShareInvites.sendInvite(retrying: failing, timeout: 5, lookup: { id in id == "f" ? .link(url) : .used }, start: start)
        #expect(landed.outcome == .link(url, participantID: "f"))
        #expect(made.count == 2)

        // L3: a fresh attempt that fails is kept, so Try Again finds it if its save
        // landed after all, instead of making a second invite.
        func failingStart() -> ShareInvites.InviteAttempt {
            _ = made.next()
            return ShareInvites.InviteAttempt(participantID: "late") { .failed }
        }
        let failed = await ShareInvites.sendInvite(retrying: nil, timeout: 5, lookup: { _ in .used }, start: failingStart)
        #expect(failed.outcome == .failed)
        #expect(failed.pending?.participantID == "late")
        let found = await ShareInvites.sendInvite(retrying: failed.pending, timeout: 5, lookup: { id in id == "late" ? .link(url) : .used }, start: failingStart)
        #expect(found.outcome == .link(url, participantID: "late"))
        #expect(made.count == 3)

        // Cross-check S0: iCloud unreadable on Try Again: no second invite, the first is kept.
        let unreadable = await ShareInvites.sendInvite(retrying: failing, timeout: 5, lookup: { _ in .unreachable }, start: start)
        #expect(unreadable.outcome == .failed)
        #expect(unreadable.pending?.participantID == "f")
        #expect(made.count == 3)
    }

    /// B7: answering from the alert says "iCloud didn't respond" only when it didn't.
    @Test func anAnswerThatFoundNothingToAnswerIsNotAFailure() {
        #expect(!ShareInvites.answerNeedsRetryNotice(.done))
        #expect(!ShareInvites.answerNeedsRetryNotice(.gone))
        #expect(ShareInvites.answerNeedsRetryNotice(.failed))
        #expect(ShareInvites.answerNeedsRetryNotice(nil))
    }

    /// B10: a timed-out Stop Sharing or switch may still land, so it never says
    /// "Nothing changed".
    @Test func aTimeoutNeverSaysNothingChanged() {
        #expect(PeopleShareSection.problem(after: true) == nil)
        #expect(PeopleShareSection.problem(after: false)?.contains("Nothing changed") == true)
        #expect(PeopleShareSection.problem(after: nil).map { !$0.contains("Nothing changed") } == true)
        // Signed out: says so (cross-check M2), never on success.
        #expect(PeopleShareSection.problem(after: false, account: .noAccount) == ShareInvites.failureText(for: .noAccount))
        #expect(PeopleShareSection.problem(after: nil, account: .noAccount) == ShareInvites.failureText(for: .noAccount))
        #expect(PeopleShareSection.problem(after: true, account: .noAccount) == nil)
    }

    /// B11: a request alert's tap never closes an open sheet for a timer that's gone, and
    /// waits while another sheet is up instead of being dropped.
    @Test func aRequestAlertTapKeepsWhatIsOpen() {
        let a = TimerPayload(id: "a", label: "A", endDate: Date().addingTimeInterval(60), duration: 60, kind: .timer)
        let b = TimerPayload(id: "b", label: "B", endDate: Date().addingTimeInterval(60), duration: 60, kind: .timer)
        #expect(ContentView.peopleSheetRequest(for: "gone", stored: [a], showing: "a", otherSheetUp: false) == .ignore)
        #expect(ContentView.peopleSheetRequest(for: "a", stored: [a], showing: "a", otherSheetUp: false) == .ignore)
        #expect(ContentView.peopleSheetRequest(for: "a", stored: [a], showing: nil, otherSheetUp: false) == .open(a))
        #expect(ContentView.peopleSheetRequest(for: "b", stored: [a, b], showing: "a", otherSheetUp: false) == .replace(b))
        #expect(ContentView.peopleSheetRequest(for: "b", stored: [a, b], showing: nil, otherSheetUp: true) == .later)
        #expect(ContentView.peopleSheetRequest(for: "b", stored: [a, b], showing: "a", otherSheetUp: true) == .later)
    }

    /// B12: onAppear and the move to the front both retry pending requests at launch:
    /// one accept per request at a time.
    @Test func aPendingRequestIsRetriedOnceAtATime() {
        let id = "retry-\(UUID().uuidString)"
        #expect(ShareInvites.PendingRequests.beginRetry(timerID: id))
        #expect(!ShareInvites.PendingRequests.beginRetry(timerID: id))
        ShareInvites.PendingRequests.endRetry(timerID: id)
        #expect(ShareInvites.PendingRequests.beginRetry(timerID: id))
        ShareInvites.PendingRequests.endRetry(timerID: id)
    }

    /// Owner's pick (2026-12-17): the two refusals that no retry can fix say only why;
    /// Try Again stays where trying again can work (iCloud down, slow).
    @Test func theInviteSheetOffersTryAgainOnlyWhereItCanWork() {
        #expect(!InviteSheet.offersRetry(after: .notOwner))
        #expect(!InviteSheet.offersRetry(after: .everyoneShare))
        #expect(InviteSheet.offersRetry(after: .failed))
        #expect(InviteSheet.offersRetry(after: .timedOut(participantID: "p")))
        #expect(InviteSheet.offersRetry(after: nil))
    }
}

/// Tests that swap the App Group stores (`ShareInviteMemoryStore.defaults`, which also
/// holds the heard requests): one at a time.
@Suite(.serialized)
struct ShareInviteStoreTests {
    private func withScratchDefaults(_ body: () throws -> Void) rethrows {
        let saved = ShareInviteMemoryStore.defaults
        let suite = "ShareInviteStoreTests.\(UUID().uuidString)"
        ShareInviteMemoryStore.defaults = UserDefaults(suiteName: suite)
        defer {
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
            ShareInviteMemoryStore.defaults = saved
        }
        try body()
    }

    private func request(_ timerID: String, _ requesterID: String = "r1") -> CloudSyncController.AccessRequestAnnouncement {
        CloudSyncController.AccessRequestAnnouncement(timerID: timerID, label: "Homework", requesterID: requesterID, name: "Alex")
    }

    @Test func memoryStoreKeepsEachTimerApartAndForgets() {
        withScratchDefaults {
            ShareInvites.MemoryStore.update("t1") { $0.removed["s"] = "Sam" }
            ShareInvites.MemoryStore.update("t2") { $0.labels["g"] = "Grandma" }
            #expect(ShareInvites.MemoryStore.get("t1").removed == ["s": "Sam"])
            #expect(ShareInvites.MemoryStore.get("t2").labels == ["g": "Grandma"])
            ShareInvites.forgetRemoved("s", in: "t1")
            #expect(ShareInvites.MemoryStore.get("t1") == ShareInvites.Memory())
        }
    }

    /// A request heard by a process that ends before announcing it must still be there
    /// for the next one (the pull already saved its change token).
    @Test func heardRequestsPersistUntilAnnouncedOnce() {
        withScratchDefaults {
            let t1 = "heard-\(UUID().uuidString)", t2 = "heard-\(UUID().uuidString)"
            let a = CloudSyncController.AccessRequestAnnouncement(timerID: t1, label: "Homework", requesterID: "r1", name: "Alex")
            let b = CloudSyncController.AccessRequestAnnouncement(timerID: t2, label: "Piano", requesterID: "r1", name: "Alex")
            CloudSyncController.rememberHeard([a])
            CloudSyncController.rememberHeard([a, b])
            // Stored, not in memory: read straight from the defaults.
            #expect(ShareInviteMemoryStore.defaults?.data(forKey: "heardAccessRequests.v1") != nil)
            #expect(CloudSyncController.takeAccessRequestAnnouncements(limit: 1) == [a])
            #expect(CloudSyncController.takeAccessRequestAnnouncements() == [b])
            #expect(CloudSyncController.takeAccessRequestAnnouncements().isEmpty)
            #expect(ShareInviteMemoryStore.get(t1).announced == ["r1"])
            #expect(ShareInviteMemoryStore.get(t2).announced == ["r1"])
        }
    }

    /// B3: a request already announced isn't heard again (the check used to sit outside
    /// the lock, in `collectAccessRequests`), even with collecting and announcing racing.
    @Test func anAnnouncedRequestIsNeverAnnouncedTwice() {
        withScratchDefaults {
            let a = request("dup-\(UUID().uuidString)")
            CloudSyncController.rememberHeard([a])
            #expect(CloudSyncController.takeAccessRequestAnnouncements() == [a])
            CloudSyncController.rememberHeard([a])
            #expect(CloudSyncController.takeAccessRequestAnnouncements().isEmpty)

            let b = request("race-\(UUID().uuidString)")
            let lock = NSLock()
            var taken = 0
            DispatchQueue.concurrentPerform(iterations: 64) { _ in
                CloudSyncController.rememberHeard([b])
                let got = CloudSyncController.takeAccessRequestAnnouncements().filter { $0 == b }.count
                lock.withLock { taken += got }
            }
            #expect(taken == 1)
        }
    }

    /// B7: Stop Sharing, an account change or a delete forgets the timer's requests not
    /// announced yet — announcing one later offered buttons that could only fail.
    @Test func forgettingATimersSharingDropsItsHeardRequests() {
        withScratchDefaults {
            let gone = "forget-\(UUID().uuidString)", kept = "keep-\(UUID().uuidString)", stopped = "stop-\(UUID().uuidString)"
            CloudSyncController.rememberHeard([request(gone), request(kept), request(stopped)])
            ShareInviteMemoryStore.remove(gone)
            CloudLinkStore.set(CloudLink(timerID: stopped, recordName: stopped, zoneName: "SharedTimers", zoneOwnerName: "__defaultOwner__",
                                         isOwner: true, shareRecordName: "share"))
            CloudSyncController.didStopSharing(timerID: stopped)
            CloudLinkStore.remove(timerID: stopped)
            #expect(CloudSyncController.takeAccessRequestAnnouncements() == [request(kept)])
        }
    }

    /// B3 across processes: one claim per request among everyone woken by the same push.
    @Test func onlyOneProcessClaimsARequest() throws {
        let saved = CloudSyncController.AccessRequestClaims.directory
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("claims-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        CloudSyncController.AccessRequestClaims.directory = dir
        defer {
            CloudSyncController.AccessRequestClaims.directory = saved
            try? FileManager.default.removeItem(at: dir)
        }
        let now = Date()
        #expect(CloudSyncController.AccessRequestClaims.claim(timerID: "t", requesterID: "r", now: now))
        #expect(!CloudSyncController.AccessRequestClaims.claim(timerID: "t", requesterID: "r", now: now.addingTimeInterval(5)))
        #expect(CloudSyncController.AccessRequestClaims.claim(timerID: "t", requesterID: "other", now: now))
        // Expired: a later request from the same person can be announced.
        #expect(CloudSyncController.AccessRequestClaims.claim(timerID: "t", requesterID: "r",
                                                               now: now.addingTimeInterval(CloudSyncController.AccessRequestClaims.lifetime + 1)))
        let lock = NSLock()
        var wins = 0
        DispatchQueue.concurrentPerform(iterations: 32) { _ in
            if CloudSyncController.AccessRequestClaims.claim(timerID: "race", requesterID: "r") { lock.withLock { wins += 1 } }
        }
        #expect(wins == 1)
    }
}

/// 1.0.13 B8: a request whose metadata had no root record must still name a timer,
/// or the app's PendingRequests would store it under "" and never add the timer.
struct AccessRequestTimerIDTests {
    private let url = URL(string: "https://www.icloud.com/share/0abcDEF#Timer")!

    @Test func anEmptyTimerIDTakesTheLinksOwn() {
        let request = CloudSyncController.AccessRequestNeeded(shareURL: url, timerID: "", label: "Pasta", ownerName: "Sam")
        let filled = request.withTimerID(fallback: "LINK-ID")
        #expect(filled.timerID == "LINK-ID")
        #expect(filled.id == "LINK-ID")
        #expect(filled.shareURL == url && filled.label == "Pasta" && filled.ownerName == "Sam")
    }

    @Test func aKnownTimerIDIsKept() {
        let request = CloudSyncController.AccessRequestNeeded(shareURL: url, timerID: "ROOT-ID", label: "Pasta", ownerName: nil)
        #expect(request.withTimerID(fallback: "LINK-ID") == request)
    }
}
