import CloudKit
import Foundation
import Testing
@testable import sharedTimer

/// The owner's sharing picks for 1.0.16 (2026-12-19): E1 B, E3 C, E4 B.
@Suite(.serialized)
struct SharingPicksTests {
    private func link(_ id: String, owner: Bool, share: String? = "share") -> CloudLink {
        CloudLink(timerID: id, recordName: id, zoneName: "SharedTimers",
                  zoneOwnerName: owner ? CKCurrentUserDefaultName : "_other", isOwner: owner, shareRecordName: share)
    }

    // MARK: E1 B — the first Share opens the invite card

    @Test func firstShareOpensTheInviteOnlyWhenNobodysOn() {
        // Never shared, no invite made here: straight to the invite.
        #expect(PeopleShareSection.opensInviteFirst(link: nil, hasInviteMemory: false, fits: true))
        // An own iCloud record not shared yet.
        #expect(PeopleShareSection.opensInviteFirst(link: link("a", owner: true, share: nil), hasInviteMemory: false, fits: true))
        // A share exists (per-person or the older kind): People, as before.
        #expect(!PeopleShareSection.opensInviteFirst(link: link("a", owner: true), hasInviteMemory: false, fits: true))
        // An invite made here whose share iCloud hasn't confirmed: People shows it.
        #expect(!PeopleShareSection.opensInviteFirst(link: nil, hasInviteMemory: true, fits: true))
        // A sequence too long to share: People's note says so instead.
        #expect(!PeopleShareSection.opensInviteFirst(link: nil, hasInviteMemory: false, fits: false))
        // A copy still joining someone else's share (cross-check N2).
        #expect(!PeopleShareSection.opensInviteFirst(link: nil, hasInviteMemory: false, fits: true, joiningElsewhere: true))
    }

    /// N2: no invite while this phone is still joining someone else's share of the timer.
    @Test func noInviteWhileJoiningSomeoneElsesShare() {
        #expect(!ShareInvites.mayInvite(stored: true, pendingDelete: false, acceptInFlight: false, joiningElsewhere: true))
        let id = "n2-" + UUID().uuidString
        #expect(!ShareInvites.isJoiningElsewhere(timerID: id))
        let url = URL(string: "https://www.icloud.com/share/n2")!
        ShareInvites.PendingRequests.set(.init(shareURL: url, label: "Pasta", ownerName: nil, askedAt: Date()), timerID: id)
        defer { ShareInvites.PendingRequests.set(nil, timerID: id) }
        #expect(ShareInvites.isJoiningElsewhere(timerID: id))
        // Once joined (a link), it's that share's timer: People decides as before.
        CloudLinkStore.set(CloudLink(timerID: id, recordName: id, zoneName: "z", zoneOwnerName: "_other", isOwner: false, shareRecordName: "s"))
        defer { CloudLinkStore.remove(timerID: id) }
        #expect(!ShareInvites.isJoiningElsewhere(timerID: id))
    }

    @Test func inviteMemoryCountsOnlyInvites() {
        var memory = ShareInviteMemory()
        #expect(!PeopleShareSection.hasInvites(memory))
        // The owner's name alone (written at accept) is no invite.
        memory.ownerName = "Sam"
        #expect(!PeopleShareSection.hasInvites(memory))
        var labelled = ShareInviteMemory(); labelled.labels["p1"] = "Grandma"
        #expect(PeopleShareSection.hasInvites(labelled))
        var pending = ShareInviteMemory(); pending.pendingInvites["p1"] = 1
        #expect(PeopleShareSection.hasInvites(pending))
        var joined = ShareInviteMemory(); joined.joined["p1"] = "Jo"
        #expect(PeopleShareSection.hasInvites(joined))
        var removed = ShareInviteMemory(); removed.removed["p1"] = "Lee"
        #expect(PeopleShareSection.hasInvites(removed))
    }

    // MARK: E3 C — waiting rows, then "You're in"

    @Test func waitingRowsNewestFirst() {
        let url = URL(string: "https://www.icloud.com/share/x")!
        let older = ShareInvites.PendingRequests.Entry(shareURL: url, label: "Pasta", ownerName: "Sam", askedAt: Date(timeIntervalSince1970: 100))
        let newer = ShareInvites.PendingRequests.Entry(shareURL: url, label: "Focus", ownerName: nil, askedAt: Date(timeIntervalSince1970: 200))
        let rows = SharedRoom.waiting(["a": older, "b": newer])
        #expect(rows.map(\.id) == ["b", "a"])
        #expect(rows[1] == SharedRoom.Waiting(id: "a", label: "Pasta", ownerName: "Sam"))
    }

    @Test func waitingAndJoinedWordsWithAndWithoutTheOwnersName() {
        #expect(SharedRoom.waitingTitle(.init(id: "a", label: "Pasta", ownerName: "Sam")) == "Waiting for Sam")
        #expect(SharedRoom.waitingTitle(.init(id: "a", label: "Pasta", ownerName: nil)) == "Waiting to join")
        #expect(SharedRoom.waitingTitle(.init(id: "a", label: "Pasta", ownerName: "")) == "Waiting to join")
        #expect(SharedRoom.joinedNote(label: "Pasta", ownerName: "Sam") == "You're in: “Pasta”. Sam let you in.")
        #expect(SharedRoom.joinedNote(label: "Pasta", ownerName: nil) == "You're in: “Pasta”.")
        #expect(SharedRoom.joinedNote(label: "Pasta", ownerName: "") == "You're in: “Pasta”.")
    }

    // MARK: E4 B — "no longer shared with you", once

    @Test func goneShareIsOnlyAStoredTimerSharedWithThisPerson() {
        let links = ["joined": link("joined", owner: false), "mine": link("mine", owner: true), "left": link("left", owner: false),
                     "notStored": link("notStored", owner: false)]
        let labels = ["joined": "Pasta", "mine": "Mine", "left": "Left", "plain": "Plain"]
        let gone = CloudSyncController.goneShareLabels(["joined", "mine", "left", "notStored", "plain"], links: links,
                                                       left: ["left"], labels: labels)
        // Not the owner's own timer, not one this person left, not one already gone
        // from the phone, not a timer that was never linked.
        #expect(gone == ["joined": "Pasta"])
    }

    @Test func goneSharesAreToldOnceAndForgottenAfterADay() {
        _ = CloudLinkStore.takeGoneShares()
        let now = Date()
        CloudLinkStore.noteGoneShares(["t1": "Pasta"], now: now.addingTimeInterval(-90_000))
        CloudLinkStore.noteGoneShares(["t2": "Focus"], now: now.addingTimeInterval(-60))
        CloudLinkStore.noteGoneShares(["t3": "Run"], now: now)
        // Oldest first; the one older than a day is dropped.
        #expect(CloudLinkStore.takeGoneShares(now: now) == ["Focus", "Run"])
        // Told once.
        #expect(CloudLinkStore.takeGoneShares(now: now).isEmpty)
        // The same timer reported twice before it's told: one note.
        CloudLinkStore.noteGoneShares(["t2": "Focus"], now: now)
        CloudLinkStore.noteGoneShares(["t2": "Focus"], now: now)
        #expect(CloudLinkStore.takeGoneShares(now: now) == ["Focus"])
    }

    // MARK: Cross-check N1 — Messages' remembered bubbles

    @Test func aNewerBubbleOfARemovedTimerOpensAgain() throws {
        let defaults = try #require(UserDefaults(suiteName: "persisted-id-set-test"))
        defaults.removePersistentDomain(forName: "persisted-id-set-test")
        let set = PersistedIDSet(key: "k", defaults: defaults)
        let old = URL(string: "https://mirrornotes.org/timer?id=a&upd=1")!
        let newer = URL(string: "https://mirrornotes.org/timer?id=a&upd=2")!
        set.insert("a", bubble: old)
        // The still-selected bubble stays shut...
        #expect(set.contains("a", bubble: old))
        // ...a newer bubble of the same timer opens it again.
        #expect(!set.contains("a", bubble: newer))
        #expect(set.containsAny("a"))
        #expect(!set.containsAny("ab"))
        // Without a bubble (or from an older build), every bubble is covered.
        set.insert("b", bubble: nil)
        #expect(set.contains("b", bubble: newer))
        set.remove("a")
        #expect(!set.containsAny("a"))
        // Two weeks, then forgotten.
        set.insert("c", bubble: old, now: Date().addingTimeInterval(-15 * 86400))
        #expect(!set.contains("c", bubble: old))
    }

    // MARK: Cross-check S-N4 — an invite is cancelled only when nothing was picked

    @Test func anInviteIsCancelledOnlyWhenTheShareSheetClosedWithNothingPicked() {
        #expect(InviteSheet.cancelsInvite(activityChosen: false, completed: false))
        // Picked and done (Messages, Copy).
        #expect(!InviteSheet.cancelsInvite(activityChosen: true, completed: true))
        // Picked, then reported "not sent": some apps do after sending — kept.
        #expect(!InviteSheet.cancelsInvite(activityChosen: true, completed: false))
        #expect(!InviteSheet.cancelsInvite(activityChosen: false, completed: true))
    }

    // MARK: K1 — the local-run mark

    @Test func theLocalRunMarkIsKeptAndCleared() {
        let id = "localrun-" + UUID().uuidString
        let end = Date(timeIntervalSince1970: 1_830_000_000)
        #expect(CloudLinkStore.localRunEnd(timerID: id) == nil)
        CloudLinkStore.setLocalRun(timerID: id, end: end)
        #expect(CloudLinkStore.localRunEnd(timerID: id) == end)
        // Not shared: never kept local.
        #expect(!CloudSyncController.keepsLocalRun(timerID: id))
        CloudLinkStore.setLocalRun(timerID: id, end: nil)
        #expect(CloudLinkStore.localRunEnd(timerID: id) == nil)
        // A year and more later, forgotten.
        CloudLinkStore.setLocalRun(timerID: id, end: end, now: Date().addingTimeInterval(-401 * 86400))
        #expect(CloudLinkStore.localRunEnd(timerID: id) == nil)
        CloudLinkStore.setLocalRun(timerID: id, end: nil)
    }
}
