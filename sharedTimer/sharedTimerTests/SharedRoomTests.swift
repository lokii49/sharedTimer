import Testing
import Foundation
import CloudKit
@testable import sharedTimer

/// Glass Room stage 2: the Shared tab. Everything it shows comes from what's stored on
/// this phone (owner, 2026-12-17).
struct SharedRoomTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func timer(_ id: String, endsIn: TimeInterval = 300, updated: Date? = nil) -> TimerPayload {
        var payload = TimerPayload(id: id, label: id, endDate: now.addingTimeInterval(endsIn), duration: 600)
        payload.updatedAt = updated
        return payload
    }

    private func link(_ id: String, owner: Bool, share: String?) -> CloudLink {
        CloudLink(timerID: id, recordName: id, zoneName: "SharedTimers", zoneOwnerName: owner ? CKCurrentUserDefaultName : "_sam",
                  isOwner: owner, shareRecordName: share)
    }

    @Test func membershipFollowsTheLink() {
        let timers = [timer("mine"), timer("synced"), timer("shared"), timer("joined"), timer("joinedOld")]
        let links = ["synced": link("synced", owner: true, share: nil),
                     "shared": link("shared", owner: true, share: "s1"),
                     "joined": link("joined", owner: false, share: "s2"),
                     "joinedOld": link("joinedOld", owner: false, share: nil)]
        let sections = SharedRoom.sections(timers, links: links)
        // A timer only synced between this person's own devices isn't shared.
        #expect(sections.youShare.map(\.id) == ["shared"])
        // A participant always is, even from before participants kept the share's name.
        #expect(Set(sections.withYou.map(\.id)) == ["joined", "joinedOld"])
        // Stop Sharing (the owner keeps the link, without a share) leaves the tab.
        let stopped = ["shared": link("shared", owner: true, share: nil)]
        #expect(SharedRoom.sections(timers, links: stopped).youShare.isEmpty)
    }

    @Test func runningTimersComeFirstSoonestFirst() {
        let later = timer("later", endsIn: 900), soon = timer("soon", endsIn: 60), done = timer("done", endsIn: -60)
        let links = Dictionary(uniqueKeysWithValues: ["later", "soon", "done"].map { ($0, link($0, owner: true, share: "s-" + $0)) })
        #expect(SharedRoom.sections([done, later, soon], links: links, at: now).youShare.map(\.id) == ["soon", "later", "done"])
    }

    @Test func whoDidWhatShowsOnlyForTheStoredCopyAndNeverForThisAccount() {
        let stamp = now.addingTimeInterval(-120)
        let stored = timer("t", updated: stamp)
        let maya = SharedRoom.BaseFacts(name: "Maya", action: "paused", updatedAt: stamp.addingTimeInterval(0.4), byThisAccount: false)
        #expect(SharedRoom.lastChange(maya, stored: stored)?.phrase == "Maya paused")
        // This phone changed it since (its own pause isn't Maya's).
        #expect(SharedRoom.lastChange(maya, stored: timer("t", updated: stamp.addingTimeInterval(30))) == nil)
        // This account's own change, on this or another of its devices.
        let own = SharedRoom.BaseFacts(name: "Maya", action: "paused", updatedAt: stamp, byThisAccount: true)
        #expect(SharedRoom.lastChange(own, stored: stored) == nil)
        // No stamp on either side: nothing to match.
        #expect(SharedRoom.lastChange(maya, stored: timer("t")) == nil)
        #expect(SharedRoom.lastChange(SharedRoom.BaseFacts(name: "Maya", action: "paused", updatedAt: nil, byThisAccount: false), stored: stored) == nil)
        #expect(SharedRoom.lastChange(nil, stored: stored) == nil)
    }

    @Test func baseFactsComeFromTheArchivedServerRecord() {
        let record = CKRecord(recordType: "Timer", recordID: CKRecord.ID(recordName: "t"))
        #expect(SharedRoom.facts(from: record) == nil)
        record["lastActorName"] = "Sam" as CKRecordValue
        record["lastAction"] = "extended" as CKRecordValue
        record["updatedAt"] = now as CKRecordValue
        #expect(SharedRoom.facts(from: record) == SharedRoom.BaseFacts(name: "Sam", action: "extended", updatedAt: now, byThisAccount: nil))
    }

    @Test func captionsSayWhoChangedItOrWhoIsOnIt() {
        let change = SharedRoom.LastChange(phrase: "Maya paused", at: now.addingTimeInterval(-120))
        let ago = SharedRoom.relative(change.at, now: now)
        #expect(SharedRoom.caption(side: .youShare, change: change, ownerName: nil, summary: nil, now: now) == "Maya paused · " + ago)
        let people = PeopleSummary(joinedNames: ["Sam"], joined: 4, notOpened: 1)
        #expect(SharedRoom.caption(side: .youShare, change: nil, ownerName: nil, summary: people, now: now) == "4 joined · 1 invite not opened")
        #expect(SharedRoom.caption(side: .youShare, change: nil, ownerName: nil, summary: PeopleSummary(joined: 1, notOpened: 3), now: now)
                == "1 joined · 3 invites not opened")
        #expect(SharedRoom.caption(side: .youShare, change: nil, ownerName: nil, summary: PeopleSummary(), now: now) == "No one has joined yet")
        #expect(SharedRoom.caption(side: .youShare, change: nil, ownerName: nil, summary: nil, now: now) == nil)
        #expect(SharedRoom.caption(side: .withYou, change: change, ownerName: "Sam", summary: nil, now: now) == "From Sam · Maya paused · " + ago)
        #expect(SharedRoom.caption(side: .withYou, change: nil, ownerName: "Sam", summary: nil, now: now) == "From Sam")
        #expect(SharedRoom.caption(side: .withYou, change: nil, ownerName: nil, summary: nil, now: now) == nil)
    }

    @Test func theDetailLineSaysWhoIsOnItThenWhoChangedIt() {
        // G7, owner: "You, Maya · Maya paused 2 min ago".
        #expect(SharedRoom.detailLine(isOwner: true, summary: PeopleSummary(joinedNames: ["Maya"], joined: 1), ownerName: nil, change: "Maya paused 2 min ago")
                == [String(localized: "You"), "Maya"].formatted(.list(type: .and, width: .narrow)) + " · Maya paused 2 min ago")
        #expect(SharedRoom.detailLine(isOwner: true, summary: nil, ownerName: nil, change: nil) == String(localized: "You"))
        // B2: an invite not opened, and a joined person with no name, show.
        let waiting = SharedRoom.detailLine(isOwner: true, summary: PeopleSummary(joinedNames: ["Maya"], joined: 2, notOpened: 1), ownerName: nil, change: nil)
        #expect(waiting.contains(String(localized: "\(2) joined")))
        #expect(waiting.contains(String(localized: "\(1) invites not opened")))
        #expect(waiting.hasPrefix(String(localized: "You")))
        // G8, shared with you: "Shared by Sam · Sam extended".
        #expect(SharedRoom.detailLine(isOwner: false, summary: nil, ownerName: "Sam", change: "Sam extended") == "Shared by Sam · Sam extended")
        // Someone asking leads the owner's line; never shown to someone it was shared with.
        let asking = PeopleSummary(joinedNames: ["Maya"], joined: 1, askingNames: ["Sam"], asking: 1)
        #expect(SharedRoom.detailLine(isOwner: true, summary: asking, ownerName: nil, change: nil).hasPrefix(String(localized: "Sam asks to join")))
        let two = PeopleSummary(joinedNames: [], joined: 0, askingNames: ["Sam", "Ana"], asking: 2)
        #expect(SharedRoom.detailLine(isOwner: true, summary: two, ownerName: nil, change: nil).hasPrefix(String(localized: "2 people ask to join")))
        #expect(!SharedRoom.detailLine(isOwner: false, summary: asking, ownerName: "Sam", change: nil).contains(String(localized: "Sam asks to join")))
        #expect(SharedRoom.detailLine(isOwner: false, summary: nil, ownerName: nil, change: nil) == "")
    }

    @Test func askingToJoinNamesOnePersonOrCountsSeveral() {
        #expect(SharedRoom.askText(PeopleSummary(askingNames: ["Leo"], asking: 1)) == "Leo asks to join")
        #expect(SharedRoom.askText(PeopleSummary(asking: 1)) == "Someone asks to join")
        #expect(SharedRoom.askText(PeopleSummary(askingNames: ["Leo"], asking: 2)) == "2 people ask to join")
        #expect(SharedRoom.askText(PeopleSummary()) == nil)
        #expect(SharedRoom.askText(nil) == nil)
    }

    @Test func initialsComeFromNames() {
        #expect(SharedRoom.initials(["sam", "Maya", "  ", "李雷", "Al", "Bo", "Cy"]) == ["S", "M", "李", "A"])
    }

    /// The summary is taken from the same list People shows, so an invite without a
    /// typed name still counts.
    @Test func peopleSummaryCountsEveryRowOfPeople() {
        let people: [ShareInvites.Person] = [
            .init(id: "own", name: "Lokesh", label: nil, status: .owner, access: nil),
            .init(id: "s", name: "Sam", label: nil, status: .opened, access: .viewOnly),
            .init(id: "x", name: nil, label: nil, status: .opened, access: .canChange),
            .init(id: "g", name: nil, label: "Grandma", status: .notOpened, access: .viewOnly),
            .init(id: "u", name: nil, label: nil, status: .notOpened, access: .viewOnly),
            .init(id: "l", name: "Lee", label: nil, status: .letIn, access: .viewOnly),
            .init(id: "j", name: "Jo", label: nil, status: .removed, access: nil),
            .init(id: "request:r", name: "Rita", label: nil, status: .asked, access: nil),
            .init(id: "request:q", name: nil, label: nil, status: .asked, access: nil)
        ]
        // Someone let in counts as joined, not as an invite not opened (O7).
        #expect(ShareInvites.summary(of: people) == PeopleSummary(joinedNames: ["Sam", "Lee"], joined: 3, notOpened: 2, askingNames: ["Rita"], asking: 2))
    }

    /// Memory written by an older build (no summary, no owner name) still decodes.
    @Test func inviteMemoryFromBeforeTheSummaryDecodes() throws {
        let old = #"{"labels":{"a":"Grandma"},"joined":{},"removed":{},"lastAccess":{},"announced":[],"pendingInvites":{}}"#
        let memory = try JSONDecoder().decode(ShareInviteMemory.self, from: Data(old.utf8))
        #expect(memory.labels == ["a": "Grandma"] && memory.summary == nil && memory.ownerName == nil)
        var withSummary = memory
        withSummary.summary = PeopleSummary(joined: 1)
        withSummary.ownerName = "Sam"
        let round = try JSONDecoder().decode(ShareInviteMemory.self, from: JSONEncoder().encode(withSummary))
        #expect(round == withSummary)
    }
}
