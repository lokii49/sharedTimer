//
//  ShareInvites.swift
//  Shared (app + Messages; excluded from Clip, Widget and the notification service)
//
//  Per-person sharing (owner's picks 2026-12-09; mockups on canvas
//  AToqhPSKMx8otVCHVW3sLP, row "Per person"). A new share is a PRIVATE CKShare
//  (publicPermission .none) whose people are one-time invite links
//  (`CKShareParticipant.oneTimeURLParticipant()`, iOS 18+), each with its own
//  permission, which the owner can switch at any time. A share made before this
//  (publicPermission .readWrite, "anyone with the link") stays as it is until the owner
//  switches it, which removes everyone on it: CloudKit can't mix the two kinds.
//
//  Needs the `com.apple.developer.icloud-extended-share-access` entitlement
//  (InProcessOneTimeLinks, InProcessShareOwnerParticipantInfo,
//  InProcessShareAccessRequests) in the app and the Messages extension: without it
//  CloudKit raises when an invite is added.
//
//  Verified against real iCloud on two phones (TwoDeviceClashTests invite-* roles,
//  2026-12-09): each invite's permission is enforced; opening a second invite doesn't
//  upgrade an existing member; switches reach the member at once; a member who leaves
//  turns back into an unused invite (so "Removed it" is only known on this phone); asking
//  to join works through the plain URL and through a cancelled invite; joins and requests
//  show up in the owner's zone changes; a build without the entitlement can accept.
//

import CloudKit
import Foundation
import UserNotifications

enum ShareInvites {

    // MARK: - What the owner sees (pure)

    enum Status: Equatable {
        /// `letIn`: someone who asked to join and was let in, who hasn't joined yet.
        case owner, notOpened, opened, removed, asked, letIn
    }

    /// One row of the People list.
    struct Person: Equatable, Identifiable {
        /// The participant's id; "request:<id>" for someone asking to join.
        let id: String
        /// Their iCloud name, when iCloud gives one (it may not).
        let name: String?
        /// What the owner typed when inviting ("Grandma"). This phone only.
        let label: String?
        let status: Status
        /// nil for the owner, someone removed and someone asking.
        let access: CloudSyncController.ShareAccess?

        var displayName: String? { name ?? label }
        var isRequest: Bool { status == .asked }
        /// The id CloudKit knows a requester by, for approve/deny.
        var requesterID: String? { isRequest ? String(id.dropFirst("request:".count)) : nil }
    }

    /// A participant reduced to what the list needs, so `reconcile` runs without CloudKit.
    /// CloudKit's acceptance status, so a guess (unknown) never cancels anyone's invite.
    enum MemberStatus: Equatable { case unknown, pending, accepted, removed }

    struct Member: Equatable {
        let id: String
        let isOwner: Bool
        let status: MemberStatus
        let access: CloudSyncController.ShareAccess?
        let name: String?
        /// The slot carries someone's iCloud identity. An invite nobody opened has none;
        /// iCloud keeps the identity when someone who joined uses Remove Me and the slot
        /// goes back to pending (seen on two phones, 2026-12-10). So pending + claimed =
        /// they joined and left, even if this phone never saw them join.
        var claimed = false
        /// Someone who asked to join and was let in (`isApprovedRequester`). Added by
        /// lookup, so their slot carries their identity from the start: pending + approved
        /// means let in and not joined yet — never "joined and left".
        var approved = false
    }

    struct Requester: Equatable {
        let id: String
        let name: String?
    }

    /// This phone's memory of one timer's invites (CloudLink.swift, so
    /// `CloudLinkStore.remove` can clear it in every target).
    typealias Memory = ShareInviteMemory
    typealias MemoryStore = ShareInviteMemoryStore

    struct Reconciled: Equatable {
        let people: [Person]
        let memory: Memory
        /// Invites to cancel: members who left. Their link would otherwise let anyone
        /// holding it join again.
        let toRevoke: [String]
    }

    /// How long an invite that hasn't shown up in the share yet keeps its typed name and
    /// rights (`Memory.pendingInvites`): a save still on its way lands well within this.
    static let inviteLandingWindow: TimeInterval = 3600

    /// The People list from the share's members, its requesters and this phone's memory.
    /// Order: the owner, then members as CloudKit lists them, then removed, then asking.
    static func reconcile(members: [Member], requesters: [Requester], memory: Memory, now: Date = Date()) -> Reconciled {
        var memory = memory
        var people: [Person] = []
        var toRevoke: [String] = []
        for member in members where member.isOwner {
            people.append(Person(id: member.id, name: member.name, label: nil, status: .owner, access: nil))
        }
        for member in members where !member.isOwner {
            // An invite its send gave up on, not opened: its link went to nobody.
            if memory.abandoned[member.id] != nil, member.status == .pending, memory.joined[member.id] == nil, !member.claimed {
                toRevoke.append(member.id)
                memory.labels[member.id] = nil
                memory.lastAccess[member.id] = nil
                continue
            }
            let label = memory.labels[member.id]
            if member.status != .removed, let access = member.access {
                memory.lastAccess[member.id] = access == .viewOnly ? "view" : "change"
            }
            switch member.status {
            case .accepted:
                memory.joined[member.id] = member.name ?? label ?? memory.joined[member.id] ?? ""
                memory.removed[member.id] = nil
                people.append(Person(id: member.id, name: member.name, label: label, status: .opened, access: member.access))
            case .pending where member.approved && memory.joined[member.id] == nil && memory.removed[member.id] == nil:
                people.append(Person(id: member.id, name: member.name, label: label, status: .letIn, access: member.access))
            case .pending, .removed:
                let seenJoined = memory.joined[member.id]
                if seenJoined != nil || (member.claimed && !member.approved) {
                    // Joined before, and now unused again (Remove Me) or removed: they left.
                    // Until the cancel lands this runs again with `joined` already cleared
                    // and often no name from iCloud: keep the name already shown.
                    memory.removed[member.id] = [seenJoined, memory.removed[member.id], member.name, label]
                        .compactMap { $0 }.first { !$0.isEmpty } ?? ""
                    memory.joined[member.id] = nil
                    toRevoke.append(member.id)
                } else if memory.removed[member.id] != nil || member.status == .removed {
                    // Left earlier and the cancel didn't land yet, or a removed slot: cancel it.
                    toRevoke.append(member.id)
                } else {
                    people.append(Person(id: member.id, name: nil, label: label, status: .notOpened, access: member.access))
                }
            case .unknown:
                // Don't act on a guess: show what was last known.
                if memory.joined[member.id] != nil {
                    people.append(Person(id: member.id, name: member.name ?? memory.joined[member.id].flatMap { $0.isEmpty ? nil : $0 },
                                         label: label, status: .opened, access: member.access))
                } else if memory.removed[member.id] == nil {
                    people.append(Person(id: member.id, name: nil, label: label, status: .notOpened, access: member.access))
                }
            }
        }
        // Someone who left and was let in again (a new slot): drop their "Removed it" row.
        let joinedNames = Set(members.filter { $0.status == .accepted && !$0.isOwner }.compactMap(\.name))
        for (id, who) in memory.removed where !who.isEmpty && joinedNames.contains(who) && !members.contains(where: { $0.id == id }) {
            memory.removed[id] = nil
            memory.labels[id] = nil
            memory.lastAccess[id] = nil
        }
        let present = Set(members.map(\.id))
        // Kept until gone from the share, or a day if it never lands.
        memory.abandoned = memory.abandoned.filter { present.contains($0.key) || now.timeIntervalSince1970 - $0.value < 86400 }
        // Invites made here and not in the share yet: kept with their name and rights until
        // they land (then they're members) or the window passes (the save never landed).
        let landingCutoff = now.timeIntervalSince1970 - inviteLandingWindow
        memory.pendingInvites = memory.pendingInvites.filter { !present.contains($0.key) && $0.value > landingCutoff }
        let onTheirWay = Set(memory.pendingInvites.keys)
        // Joined people gone from the share: the owner removed them (here or on another device).
        for id in memory.joined.keys where !present.contains(id) { memory.joined[id] = nil }
        for (id, who) in memory.removed.sorted(by: { $0.key < $1.key }) {
            people.append(Person(id: id, name: who.isEmpty ? nil : who, label: memory.labels[id], status: .removed, access: nil))
        }
        for requester in requesters {
            people.append(Person(id: "request:" + requester.id, name: requester.name, label: nil, status: .asked, access: nil))
        }
        // A request that's gone (let in, turned down, withdrawn) may be announced again later.
        let asking = Set(requesters.map(\.id))
        memory.announced.removeAll { !asking.contains($0) }
        for id in memory.labels.keys where !present.contains(id) && memory.removed[id] == nil && !onTheirWay.contains(id) { memory.labels[id] = nil }
        for id in memory.lastAccess.keys where !present.contains(id) && memory.removed[id] == nil && !onTheirWay.contains(id) { memory.lastAccess[id] = nil }
        return Reconciled(people: people, memory: memory, toRevoke: toRevoke)
    }

    /// What the owner's sheet shows.
    enum Mode: Equatable {
        /// Not shared yet (or shared and then stopped): the first invite creates the share.
        case notShared
        /// A share from before invites: one permission for everyone on the link.
        case everyone(access: CloudSyncController.ShareAccess?, joined: Int, url: URL?)
        case invites([Person])
    }

    /// What creating an invite came to. The UI words each case differently.
    enum InviteOutcome: Equatable {
        case link(URL, participantID: String)
        /// The timer has an "everyone on the link" share: switch it to invites first.
        case everyoneShare
        /// Someone else's timer.
        case notOwner
        case failed
        /// No answer in time. The invite may still land: retry with `inviteURL(for:participantID:)`
        /// before creating another, so one person doesn't get two.
        case timedOut(participantID: String)
        /// The timer was deleted, or is being deleted or accepted from a link, so no
        /// invite was made. iCloud was never asked (it was blamed, audit M7).
        case timerUnavailable
    }

    /// Why iCloud can't be used right now, from the account itself, so a failure says
    /// what to do instead of "iCloud didn't answer" (audit M2/E5).
    enum ICloudProblem: Equatable {
        case noAccount, restricted, notReady
    }

    static func iCloudProblem() async -> ICloudProblem? {
        switch try? await CKContainer(identifier: "iCloud.com.lokesh.sharedTimer").accountStatus() {
        case .noAccount?: .noAccount
        case .restricted?: .restricted
        case .temporarilyUnavailable?: .notReady
        default: nil
        }
    }

    /// What to say when sharing didn't work, with what to do next.
    static func failureText(for problem: ICloudProblem?) -> String {
        switch problem {
        case .noAccount?: String(localized: "Sign in to iCloud in Settings to share timers.")
        case .restricted?: String(localized: "iCloud can't be used on this device (Screen Time or a profile restricts it).")
        case .notReady?: String(localized: "iCloud isn't ready yet. Try again in a minute.")
        case nil: String(localized: "Couldn't reach iCloud. Check your connection, then try again.")
        }
    }

    private final class OnceFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func claim() -> Bool { lock.withLock { defer { done = true }; return !done } }
    }

    /// `work`'s result, or nil after `seconds` (the work keeps running).
    static func withTimeout<T>(_ seconds: Double, _ work: @escaping () async -> T) async -> T? {
        let once = OnceFlag()
        return await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
            Task {
                let value = await work()
                if once.claim() { continuation.resume(returning: value) }
            }
            Task {
                try? await Task.sleep(for: .seconds(seconds))
                if once.claim() { continuation.resume(returning: nil) }
            }
        }
    }

    // MARK: - From CloudKit

    static func members(of share: CKShare) -> [Member] {
        share.participants.map { participant in
            let name = participant.userIdentity.nameComponents
                .map { PersonNameComponentsFormatter.localizedString(from: $0, style: .default) }
                .flatMap { $0.isEmpty ? nil : $0 }
            return Member(id: participant.participantID,
                          isOwner: participant.role == .owner,
                          status: memberStatus(participant.acceptanceStatus),
                          access: CloudSyncController.ShareAccess(participant.permission),
                          name: name,
                          claimed: participant.role != .owner && isClaimed(participant),
                          approved: participant.role != .owner && participant.isApprovedRequester)
        }
    }

    static func isClaimed(_ participant: CKShare.Participant) -> Bool {
        participant.userIdentity.hasiCloudAccount || participant.userIdentity.lookupInfo != nil
    }

    static func memberStatus(_ status: CKShare.ParticipantAcceptanceStatus) -> MemberStatus {
        switch status {
        case .pending: .pending
        case .accepted: .accepted
        case .removed: .removed
        default: .unknown
        }
    }

    static func requesterID(_ requester: CKShare.AccessRequester) -> String {
        CloudSyncController.accessRequesterID(requester)
    }

    static func requesters(of share: CKShare) -> [Requester] {
        share.requesters.map { requester in
            let name = requester.userIdentity.nameComponents
                .map { PersonNameComponentsFormatter.localizedString(from: $0, style: .default) }
                .flatMap { $0.isEmpty ? nil : $0 }
            return Requester(id: requesterID(requester), name: name)
        }
    }

    private static var database: CKDatabase { CloudSyncController.container.privateCloudDatabase }

    private static func recordID(for link: CloudLink) -> CKRecord.ID {
        CKRecord.ID(recordName: link.recordName, zoneID: CKRecordZone.ID(zoneName: link.zoneName, ownerName: link.zoneOwnerName))
    }

    /// The owner's root record and its share (nil share = not shared).
    private static func ownerRecordAndShare(_ link: CloudLink) async throws -> (CKRecord, CKShare?) {
        let record = try await database.record(for: recordID(for: link))
        guard let shareID = record.share?.recordID else { return (record, nil) }
        return (record, try await database.record(for: shareID) as? CKShare)
    }

    private static func notifyChanged(_ timerID: String) {
        DispatchQueue.main.async { NotificationCenter.default.post(name: CloudSyncController.sharingChanged, object: timerID) }
    }

    #if DEBUG
    static let forcedInviteOutcomeKey = "debugForceInviteOutcome"
    /// UI tests (`-SeedPeople`, simulator): a fixed answer for `load`.
    nonisolated(unsafe) static var seeded: [String: Mode] = [:]
    #endif

    /// The owner's view of a timer's sharing. nil: iCloud didn't answer.
    /// Cancels the invites of people who left (see `reconcile`), so their links stop working.
    static func load(for payload: TimerPayload) async -> Mode? {
        #if DEBUG
        if let seeded = seeded[payload.id] { return seeded }
        #endif
        var stored = CloudLinkStore.get(timerID: payload.id)
        if stored == nil { stored = await adoptUnlinkedShare(timerID: payload.id) }
        guard let link = stored else { return .notShared }
        guard link.isOwner else { return nil }
        do {
            let (_, found) = try await ownerRecordAndShare(link)
            guard let share = found else { return .notShared }
            return await mode(of: share, timerID: payload.id)
        } catch let error as CKError where error.code == .unknownItem {
            return .notShared
        } catch {
            CloudSyncController.log("ShareInvites.load(\(payload.id)) failed: \(error)")
            return nil
        }
    }

    /// A share of this timer in this account's own zone that the phone has no link for
    /// (an earlier invite whose reply was lost, or Sync with iCloud off): People said
    /// "not shared" and Try Again looped (audit M1). Linked only when it has a share, so a
    /// synced-only record never turns syncing on.
    private static func adoptUnlinkedShare(timerID: String) async -> CloudLink? {
        guard !CloudLinkStore.hasLeft(timerID: timerID), !CloudLinkStore.isAcceptInFlight(timerID: timerID),
              TimerStore.loadAll().contains(where: { $0.id == timerID }) else { return nil }
        let zoneID = CKRecordZone.ID(zoneName: CloudSyncController.zoneName, ownerName: CKCurrentUserDefaultName)
        guard let record = try? await database.record(for: CKRecord.ID(recordName: timerID, zoneID: zoneID)),
              let shareID = record.share?.recordID, !CloudLinkStore.isStoppedShare(shareID.recordName),
              CloudLinkStore.get(timerID: timerID) == nil else { return nil }
        let link = CloudLink(timerID: timerID, recordName: timerID, zoneName: zoneID.zoneName,
                             zoneOwnerName: zoneID.ownerName, isOwner: true, shareRecordName: shareID.recordName)
        CloudLinkStore.set(link)
        // Whichever copy is newer wins, as a pull would decide: the record (a person on
        // the share changed it) is stored with its base; this phone's (changed since the
        // lost reply) goes up.
        let local = TimerStore.loadAll().first(where: { $0.id == timerID })
        if let server = CloudSyncController.makePayload(from: record),
           (server.updatedAt ?? .distantPast) >= (local?.updatedAt ?? .distantPast) {
            CloudSyncController.SyncBase.store(record, timerID: timerID)
            TimerStore.save(server)
            // Reload and re-arm on every open screen, as after any server copy taken in.
            await MainActor.run { NotificationCenter.default.post(name: CloudSyncController.revertedToServer, object: server) }
        } else if let local {
            CloudSyncController.pushUp(local, action: "updated")
        }
        CloudSyncController.log("ShareInvites: linked an unlinked share of \(timerID)")
        return link
    }

    /// The name People's owner row shows: iCloud's for the owner when this share gives
    /// it, else the last one iCloud gave (it leaves the name out at times, and a timer not
    /// shared yet has no share to ask), else the typed display name; nil shows "You".
    static func ownerShownName(live: String?, remembered: String?, typed: String?) -> String? {
        [live, remembered, typed].compactMap { $0 }
            .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// This account's own name as iCloud last gave it on one of its shares (the owner
    /// participant). One value for the account, never synced; an account change forgets it.
    enum OwnICloudName {
        static var defaults = UserDefaults(suiteName: "group.com.lokesh.sharedTimer")
        private static let key = "ownICloudName.v1"

        static func get() -> String? { defaults?.string(forKey: key) }

        static func remember(_ name: String?) {
            guard let name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  get() != name else { return }
            defaults?.set(name, forKey: key)
        }

        static func forget() { defaults?.removeObject(forKey: key) }
    }

    static func mode(of share: CKShare, timerID: String) async -> Mode {
        // Only an owner's own shares come here (`load` and the owner's pull).
        OwnICloudName.remember(members(of: share).first(where: \.isOwner)?.name)
        if share.publicPermission != .none {
            let joined = share.participants.filter { $0.role != .owner && $0.acceptanceStatus == .accepted }.count
            if let url = share.url { CloudLinkStore.setShareURL(url, timerID: timerID) }
            // What the offline fallback says about this share's link (nothing else wrote it).
            CloudLinkStore.setShareViewOnly(share.publicPermission == .readOnly, timerID: timerID)
            let names = members(of: share).filter { !$0.isOwner && $0.status == .accepted }.compactMap(\.name)
            MemoryStore.update(timerID) { $0.summary = PeopleSummary(joinedNames: names, joined: joined) }
            return .everyone(access: CloudSyncController.ShareAccess(share.publicPermission), joined: joined, url: share.url)
        }
        // Read and written under one lock: a separate read let a concurrent change (a
        // request marked announced, an invite's name) be overwritten by this snapshot.
        let shareMembers = members(of: share), shareRequesters = requesters(of: share)
        var reconciled: Reconciled?
        MemoryStore.update(timerID) { memory in
            let result = reconcile(members: shareMembers, requesters: shareRequesters, memory: memory)
            memory = result.memory
            memory.summary = summary(of: result.people)
            reconciled = result
        }
        guard let result = reconciled else { return .invites([]) }
        if !result.toRevoke.isEmpty {
            _ = await revoke(result.toRevoke, in: share, save: { await save($0) },
                             refetch: { try? await database.record(for: share.recordID) as? CKShare })
        }
        return .invites(result.people)
    }

    /// What the Shared tab shows of a per-person share's people (pure).
    static func summary(of people: [Person]) -> PeopleSummary {
        var result = PeopleSummary()
        for person in people {
            switch person.status {
            // Someone the owner let in is in, not an invite waiting to be opened: the
            // caption said "1 invite not opened" for them (deeper audit O7).
            case .opened, .letIn:
                result.joined += 1
                if let name = person.displayName { result.joinedNames.append(name) }
            case .notOpened: result.notOpened += 1
            case .asked:
                result.asking += 1
                if let name = person.name { result.askingNames.append(name) }
            case .owner, .removed: break
            }
        }
        return result
    }

    /// Re-reads a saved share's people into the summary only (no invite is cancelled
    /// here; `mode(of:)` does that).
    private static func rememberSummary(of share: CKShare, timerID: String) {
        let shareMembers = members(of: share), shareRequesters = requesters(of: share)
        MemoryStore.update(timerID) { memory in
            memory.summary = summary(of: reconcile(members: shareMembers, requesters: shareRequesters, memory: memory).people)
        }
    }

    /// Cancels the invites of people who left. A save refused because the share changed
    /// on the server meanwhile (someone joined or asked) is tried once more on a fresh
    /// read — without that their link kept working until the next reconcile. Someone on
    /// that fresh read who has joined again (they re-opened the link: often the very save
    /// that caused the conflict) stays.
    static func revoke(_ ids: [String], in share: CKShare, save: (CKShare) async -> CKShare?,
                       refetch: () async -> CKShare?) async -> Bool {
        var current = share
        for attempt in 0..<2 {
            let leaving = current.participants.filter { ids.contains($0.participantID) && $0.acceptanceStatus != .accepted }
            guard !leaving.isEmpty else { return true }
            for participant in leaving { current.removeParticipant(participant) }
            if await save(current) != nil { return true }
            guard attempt == 0, let fresh = await refetch() else { return false }
            current = fresh
        }
        return false
    }

    /// Saves the owner's share; nil on failure (a conflict included: the caller re-reads).
    private static func save(_ share: CKShare, extra: [CKRecord] = []) async -> CKShare? {
        do {
            let (saved, _) = try await database.modifyRecords(saving: extra + [share], deleting: [],
                                                              savePolicy: extra.isEmpty ? .ifServerRecordUnchanged : .changedKeys)
            for record in extra { if case .success(let savedRecord)? = saved[record.recordID] { CloudSyncController.SyncBase.storeIfDescribesStored(savedRecord, timerID: record.recordID.recordName) } }
            switch saved[share.recordID] {
            case .success(let record)?: return record as? CKShare
            case .failure(let error)?: CloudSyncController.log("ShareInvites.save share failed: \(error)"); return nil
            case nil: CloudSyncController.log("ShareInvites.save: no result for the share"); return nil
            }
        } catch {
            CloudSyncController.log("ShareInvites.save failed: \(error)")
            return nil
        }
    }

    /// A new private share on `record` (new or the owner's synced copy), asking-to-join on.
    private static func newPrivateShare(for record: CKRecord, label: String) -> CKShare {
        let share = CKShare(rootRecord: record)
        share.publicPermission = .none
        share.allowsAccessRequests = true
        share[CKShare.SystemFieldKey.title] = label as CKRecordValue
        return share
    }

    /// What changing the owner's share came to.
    private enum ShareChange {
        case saved(CKShare)
        /// Nothing to change: not shared (any more), or `change` found nothing to do.
        case nothing
        /// iCloud didn't take it (offline, an error, a conflict twice).
        case failed

        var share: CKShare? { if case .saved(let share) = self { share } else { nil } }
    }

    /// Runs `change` on the owner's current share and saves it, once more from a fresh
    /// read if someone else saved it in between.
    private static func modifyShare(_ payload: TimerPayload, _ change: (CKShare) -> Bool) async -> ShareChange {
        guard let link = CloudLinkStore.get(timerID: payload.id), link.isOwner else { return .nothing }
        for _ in 0..<2 {
            let found: CKShare?
            do {
                found = try await ownerRecordAndShare(link).1
            } catch let error as CKError where error.code == .unknownItem {
                return .nothing
            } catch {
                CloudSyncController.log("ShareInvites.modifyShare(\(payload.id)) read failed: \(error)")
                return .failed
            }
            guard let share = found, change(share) else { return .nothing }
            if let saved = await save(share) {
                // The Shared tab's row follows an answer to a request at once.
                if saved.publicPermission == .none { rememberSummary(of: saved, timerID: payload.id) }
                notifyChanged(payload.id)
                return .saved(saved)
            }
        }
        return .failed
    }

    /// Creates one invite link for one person, with `access`. Creates the record and a
    /// private share in the same save when the timer isn't shared yet (or its record is
    /// gone from iCloud). Only an explicit Send calls this: opening a sheet never creates
    /// an invite.
    static func createInvite(for payload: TimerPayload, access: CloudSyncController.ShareAccess, label: String?,
                             timeout: Double = 8) async -> InviteOutcome {
        return await startInvite(for: payload, access: access, label: label).outcome(timeout: timeout)
    }

    /// One invite being made. Its work keeps running past a timeout, so Try Again waits on
    /// the same work (`sendInvite(retrying:…)`) instead of making a second invite that
    /// gives the same person two links.
    final class InviteAttempt: @unchecked Sendable {
        let participantID: String
        private let task: Task<InviteOutcome, Never>

        init(participantID: String, work: @escaping () async -> InviteOutcome) {
            self.participantID = participantID
            task = Task { await work() }
        }

        /// The outcome, or `.timedOut` if it isn't in after `timeout` (it keeps going).
        func outcome(timeout: Double) async -> InviteOutcome {
            let task = task
            return await ShareInvites.withTimeout(timeout) { await task.value } ?? .timedOut(participantID: participantID)
        }
    }

    /// Starts making one invite link for one person (see `createInvite`).
    static func startInvite(for payload: TimerPayload, access: CloudSyncController.ShareAccess, label: String?) -> InviteAttempt {
        let invite = CKShare.Participant.oneTimeURLParticipant()
        invite.permission = access.permission
        let participantID = invite.participantID
        // Remembered before the save, so an invite that lands after a timeout still shows
        // with its name; `reconcile` keeps them while it's on its way (`pendingInvites`).
        let typed = label?.trimmingCharacters(in: .whitespacesAndNewlines)
        MemoryStore.update(payload.id) { memory in
            if let typed, !typed.isEmpty { memory.labels[participantID] = typed }
            memory.lastAccess[participantID] = access == .viewOnly ? "view" : "change"
            memory.pendingInvites[participantID] = Date().timeIntervalSince1970
        }
        return InviteAttempt(participantID: participantID) {
            let outcome = await addInvite(invite, to: payload)
            if case .link = outcome {
                notifyChanged(payload.id)
            } else {
                // Never landed: its name goes with the next reconcile.
                MemoryStore.update(payload.id) { $0.pendingInvites[participantID] = nil }
            }
            return outcome
        }
    }

    /// Send (or Try Again) for one person's invite. An earlier attempt still on its way is
    /// waited on, never replaced; one that failed may still have landed (`lookup` by its
    /// participant id); only then is a new invite started. Returns the attempt to keep for
    /// the next Try Again (nil once it's settled).
    static func sendInvite(retrying previous: InviteAttempt?, timeout: Double,
                           lookup: (String) async -> InviteLink,
                           start: () -> InviteAttempt) async -> (outcome: InviteOutcome, pending: InviteAttempt?) {
        #if DEBUG && targetEnvironment(simulator)
        // Screen checks only: the refusals below otherwise need a race to reach. Set by
        // the app's `-ForceInviteOutcome notOwner|everyoneShare` (App Group, so Messages
        // sees it too); any other value clears it.
        switch UserDefaults(suiteName: "group.com.lokesh.sharedTimer")?.string(forKey: forcedInviteOutcomeKey) {
        case "notOwner": return (.notOwner, nil)
        case "everyoneShare": return (.everyoneShare, nil)
        // A made-up link, to drive the system share sheet after Send.
        case "link": return (.link(URL(string: "https://mirrornotes.org/timer?debugInvite=1")!, participantID: "debug-invite"), nil)
        default: break
        }
        #endif
        if let previous {
            let outcome = await previous.outcome(timeout: timeout)
            switch outcome {
            case .timedOut: return (outcome, previous)
            case .link, .everyoneShare, .notOwner, .timerUnavailable: return (outcome, nil)
            case .failed:
                switch await lookup(previous.participantID) {
                case .link(let url): return (.link(url, participantID: previous.participantID), nil)
                // iCloud couldn't be read: the first may have landed, and another invite
                // now gave the same person a second slot (cross-check S0). Keep it.
                case .unreachable: return (.failed, previous)
                case .used: break
                }
            }
        }
        let attempt = start()
        let outcome = await attempt.outcome(timeout: timeout)
        switch outcome {
        // A failure too: its save may have reached iCloud after all, so Try Again looks
        // the invite up by its id before making another (holes L3).
        case .timedOut, .failed: return (outcome, attempt)
        case .link, .everyoneShare, .notOwner, .timerUnavailable: return (outcome, nil)
        }
    }

    /// Whether an invite may be made for this timer now: it is still stored, no delete of
    /// it is waiting to reach iCloud, and no share link for it is being accepted. Checked
    /// before and after the save (audit 2026-12-17, H1/H3): an invite that landed after a
    /// delete brought the deleted timer back for this person and the invitee, and one
    /// made while an accept was in flight forked the timer into a second record.
    /// Nor while this phone is still trying to join someone else's share of it (an accept
    /// to retry, or a request to join): an invite then made this person's own share under
    /// that id, and the retry, seeing a link, never joined the real one (cross-check N2).
    static func mayInvite(stored: Bool, pendingDelete: Bool, acceptInFlight: Bool, joiningElsewhere: Bool = false) -> Bool {
        stored && !pendingDelete && !acceptInFlight && !joiningElsewhere
    }

    /// An unlinked copy this phone is still trying to join: someone else's timer.
    static func isJoiningElsewhere(timerID: String) -> Bool {
        CloudLinkStore.get(timerID: timerID) == nil && CloudLinkStore.isJoiningSomeoneElses(timerID: timerID)
    }

    private static func mayInvite(timerID: String) -> Bool {
        mayInvite(stored: TimerStore.loadAll().contains(where: { $0.id == timerID }),
                  pendingDelete: CloudLinkStore.pendingDeletes().contains(where: { $0.timerID == timerID }),
                  acceptInFlight: CloudLinkStore.isAcceptInFlight(timerID: timerID),
                  joiningElsewhere: isJoiningElsewhere(timerID: timerID))
    }

    private static func addInvite(_ invite: CKShare.Participant, to payload: TimerPayload) async -> InviteOutcome {
        guard mayInvite(timerID: payload.id) else {
            CloudSyncController.log("ShareInvites.addInvite(\(payload.id)): timer deleted, being deleted or accepted")
            return .timerUnavailable
        }
        var saved: CKShare?
        var existing: CKRecord?
        if let link = CloudLinkStore.get(timerID: payload.id) {
            guard link.isOwner else { return .notOwner }
            do {
                let (record, found) = try await ownerRecordAndShare(link)
                if let found {
                    guard found.publicPermission == .none else { return .everyoneShare }
                    // One read, then the save (`modifyShare` reads again only after a
                    // conflict): five round trips used most of the 8 s (audit L2).
                    saved = await addToShare(found, invite: invite, payload: payload)
                    guard let saved, let url = saved.oneTimeURL(for: invite.participantID) else {
                        CloudSyncController.log("ShareInvites.addInvite(\(payload.id)): no link for the invite on the saved share")
                        return .failed
                    }
                    return .link(url, participantID: invite.participantID)
                }
                existing = record
            } catch let error as CKError where error.code == .unknownItem {
                // The record is gone from iCloud: make it again below.
            } catch {
                CloudSyncController.log("ShareInvites.addInvite(\(payload.id)) read failed: \(error)")
                return .failed
            }
        }
        let record: CKRecord
        // The newest stored copy, not the one Send captured: a pause made since then
        // would otherwise go up as running (M1).
        let uploaded = TimerStore.loadAll().first(where: { $0.id == payload.id }) ?? payload
        if let existing {
            record = existing
        } else {
            guard await withCheckedContinuation({ continuation in CloudSyncController.ensureZoneExists { continuation.resume(returning: $0) } }) else { return .failed }
            let zoneID = CKRecordZone.ID(zoneName: CloudSyncController.zoneName, ownerName: CKCurrentUserDefaultName)
            record = CKRecord(recordType: CloudSyncController.recordType, recordID: CKRecord.ID(recordName: payload.id, zoneID: zoneID))
            CloudSyncController.applyFields(from: uploaded, to: record)
            CloudSyncController.applyAttribution(action: "created", to: record)
        }
        let share = newPrivateShare(for: record, label: uploaded.label)
        share.addParticipant(invite)
        // Marked in flight until it's linked: a pull in the save window linked the new
        // record and stored the uploaded copy over a pause made meanwhile (audit H2).
        CloudLinkStore.setPushInFlight(timerID: payload.id, true)
        var linkedPush = false
        defer { if !linkedPush { CloudLinkStore.setPushInFlight(timerID: payload.id, false) } }
        saved = await save(share, extra: [record])
        if saved == nil {
            // The save's answer can be lost after iCloud took it (a dropped connection),
            // and a share left by such an earlier try makes iCloud refuse this one. Both
            // read as "couldn't make the invite" while the timer was shared after all
            // (seen 2026-12-18): read what iCloud has (audit S0).
            switch await landedShare(for: record.recordID, invite: invite, payload: payload) {
            case .ours(let share): saved = share
            case .everyone: return .everyoneShare
            case .none: break
            }
        }
        guard let saved, let url = saved.oneTimeURL(for: invite.participantID) else {
            if saved != nil { CloudSyncController.log("ShareInvites.addInvite(\(payload.id)): no link for the invite on the new share") }
            return .failed
        }
        // Deleted, or joined to someone's share, while the save was on its way: take the
        // record (and with it the share) back instead of linking it (H1/H3). A link that
        // is someone else's share is never replaced.
        // Only what this call added goes: the record it made, or else just the share on
        // the person's existing (synced) record, which their other devices still use.
        let linkNow = CloudLinkStore.get(timerID: payload.id)
        guard mayInvite(timerID: payload.id), linkNow?.isOwner != false else {
            CloudSyncController.log("ShareInvites.addInvite(\(payload.id)): timer gone or accepted meanwhile, removing what it added")
            if existing == nil {
                _ = try? await database.modifyRecords(saving: [], deleting: [record.recordID])
                CloudSyncController.SyncBase.remove(timerID: payload.id)
            } else {
                _ = try? await database.modifyRecords(saving: [], deleting: [saved.recordID])
            }
            return .timerUnavailable
        }
        CloudLinkStore.clearLeft(timerID: payload.id)
        CloudLinkStore.set(CloudLink(timerID: payload.id, recordName: record.recordID.recordName,
                                     zoneName: record.recordID.zoneID.zoneName, zoneOwnerName: CKCurrentUserDefaultName,
                                     isOwner: true, shareRecordName: saved.recordID.recordName))
        CloudLinkStore.setShareURL(nil, timerID: payload.id)
        CloudLinkStore.setShareViewOnly(false, timerID: payload.id)
        // The Shared tab's caption and the detail pill, as adding to a share already
        // does: a first invite sent from Messages showed nothing there until the
        // owner's next pull (deeper audit O5).
        rememberSummary(of: saved, timerID: payload.id)
        notifyChanged(payload.id)
        // A change made here while the save was on its way couldn't push (no link yet):
        // push it now, or the next pull put the uploaded copy back over it (M1).
        if let stored = TimerStore.loadAll().first(where: { $0.id == payload.id }),
           !CloudSyncController.changedFields(from: uploaded, to: stored, at: Date()).isEmpty {
            CloudSyncController.pushUp(stored, action: "updated")
            linkedPush = true  // the push's queue keeps the mark until it settles
        }
        return .link(url, participantID: invite.participantID)
    }

    /// Adds `invite` to the owner's share just read; once more from a fresh read after a
    /// conflict.
    private static func addToShare(_ share: CKShare, invite: CKShare.Participant, payload: TimerPayload) async -> CKShare? {
        share.addParticipant(invite)
        if let saved = await save(share) {
            rememberSummary(of: saved, timerID: payload.id)
            notifyChanged(payload.id)
            return saved
        }
        return await modifyShare(payload) { fresh in
            if fresh.participants.contains(where: { $0.participantID == invite.participantID }) { return true }
            fresh.addParticipant(invite)
            return true
        }.share
    }

    private enum LandedShare { case ours(CKShare), everyone, none }

    /// After a save of a new record and share that reported failure: the share iCloud has
    /// on that record now. Ours (the save landed after all), or one an earlier try left,
    /// which gets this invite added; an older "everyone" share is reported as such.
    private static func landedShare(for recordID: CKRecord.ID, invite: CKShare.Participant, payload: TimerPayload) async -> LandedShare {
        guard let record = try? await database.record(for: recordID), let shareID = record.share?.recordID,
              let share = try? await database.record(for: shareID) as? CKShare else {
            CloudSyncController.log("ShareInvites.landedShare(\(payload.id)): nothing on iCloud")
            return .none
        }
        if share.participants.contains(where: { $0.participantID == invite.participantID }) {
            CloudSyncController.log("ShareInvites.landedShare(\(payload.id)): the save had landed")
            return .ours(share)
        }
        guard share.publicPermission == .none else { return .everyone }
        CloudSyncController.log("ShareInvites.landedShare(\(payload.id)): an earlier try's share; adding this invite")
        guard let added = await addToShareUnlinked(share, invite: invite) else { return .none }
        return .ours(added)
    }

    private static func addToShareUnlinked(_ share: CKShare, invite: CKShare.Participant) async -> CKShare? {
        share.addParticipant(invite)
        return await save(share)
    }

    /// The link of an invite nobody has used yet, to send it again. nil once it's claimed.
    static func inviteURL(for payload: TimerPayload, participantID: String) async -> URL? {
        if case .link(let url) = await inviteLink(for: payload, participantID: participantID) { return url }
        return nil
    }

    enum InviteLink: Equatable {
        case link(URL)
        /// Someone opened it, or it was cancelled.
        case used
        /// iCloud couldn't be read: nothing is known about the invite.
        case unreachable
    }

    /// As `inviteURL`, telling "someone opened it" from "iCloud didn't answer": a
    /// resend while offline said the invite had been used, and the owner cancelled a
    /// good one (audit M4).
    static func inviteLink(for payload: TimerPayload, participantID: String) async -> InviteLink {
        guard let link = CloudLinkStore.get(timerID: payload.id) else { return await landedInviteLink(for: payload, participantID: participantID) }
        guard link.isOwner else { return .used }
        let found: CKShare?
        do {
            found = try await ownerRecordAndShare(link).1
        } catch let error as CKError where error.code == .unknownItem {
            return .used
        } catch {
            CloudSyncController.log("ShareInvites.inviteLink(\(payload.id)) read failed: \(error)")
            return .unreachable
        }
        guard let share = found,
              let participant = share.participants.first(where: { $0.participantID == participantID }),
              participant.acceptanceStatus == .pending, !isClaimed(participant),
              let url = share.oneTimeURL(for: participantID) else { return .used }
        return .link(url)
    }

    /// Try Again after a first try whose answer was lost and whose follow-up read failed
    /// too: the record and share may be on iCloud with no link here. Looked up by the
    /// timer's own record, linked as `addInvite` links it, and that invite reused — a new
    /// one gave the same person a second "not opened yet" row (cross-check S0).
    private static func landedInviteLink(for payload: TimerPayload, participantID: String) async -> InviteLink {
        guard mayInvite(timerID: payload.id) else { return .used }
        let zoneID = CKRecordZone.ID(zoneName: CloudSyncController.zoneName, ownerName: CKCurrentUserDefaultName)
        let recordID = CKRecord.ID(recordName: payload.id, zoneID: zoneID)
        let record: CKRecord, share: CKShare
        do {
            record = try await database.record(for: recordID)
            guard let shareID = record.share?.recordID, let found = try await database.record(for: shareID) as? CKShare else { return .used }
            share = found
        } catch let error as CKError where error.code == .unknownItem || error.code == .zoneNotFound {
            return .used
        } catch {
            CloudSyncController.log("ShareInvites.landedInviteLink(\(payload.id)) read failed: \(error)")
            return .unreachable
        }
        guard share.publicPermission == .none,
              let participant = share.participants.first(where: { $0.participantID == participantID }),
              participant.acceptanceStatus == .pending, !isClaimed(participant),
              let url = share.oneTimeURL(for: participantID),
              // Re-checked: linked or deleted meanwhile.
              CloudLinkStore.get(timerID: payload.id) == nil, mayInvite(timerID: payload.id) else { return .used }
        CloudLinkStore.clearLeft(timerID: payload.id)
        CloudLinkStore.set(CloudLink(timerID: payload.id, recordName: recordID.recordName, zoneName: zoneID.zoneName,
                                     zoneOwnerName: CKCurrentUserDefaultName, isOwner: true, shareRecordName: share.recordID.recordName))
        CloudLinkStore.setShareURL(nil, timerID: payload.id)
        CloudLinkStore.setShareViewOnly(false, timerID: payload.id)
        MemoryStore.update(payload.id) { $0.pendingInvites[participantID] = Date().timeIntervalSince1970 }
        // A change made since that upload goes up now, as after `addInvite` (M1).
        if let uploaded = CloudSyncController.makePayload(from: record),
           let stored = TimerStore.loadAll().first(where: { $0.id == payload.id }),
           !CloudSyncController.changedFields(from: uploaded, to: stored, at: Date()).isEmpty {
            CloudSyncController.pushUp(stored, action: "updated")
        }
        notifyChanged(payload.id)
        return .link(url)
    }

    /// Switches what one person can do. They see it at once.
    static func setAccess(_ access: CloudSyncController.ShareAccess, for participantID: String, in payload: TimerPayload) async -> Bool {
        await changeAccess(access, for: participantID, in: payload) == .done
    }

    /// `setAccess`, telling "they're gone already" (`.gone`, no error to show) from a
    /// failure: People showed "Couldn't reach iCloud" for a person who had just left
    /// (deeper audit O3).
    static func changeAccess(_ access: CloudSyncController.ShareAccess, for participantID: String, in payload: TimerPayload) async -> Answer {
        let change = await modifyShare(payload) { share in
            guard let participant = share.participants.first(where: { $0.participantID == participantID }) else { return false }
            participant.permission = access.permission
            return true
        }
        switch change {
        case .saved:
            MemoryStore.update(payload.id) { $0.lastAccess[participantID] = access == .viewOnly ? "view" : "change" }
            return .done
        case .nothing: return .gone
        case .failed: return .failed
        }
    }

    /// An invite a send gave up on (Messages, or the app's invite card closed with one
    /// still on its way): cancelled once it lands (within a minute), or at once if a
    /// "failed" save landed after all. Left, it sat in People as "not opened yet" with a
    /// working link nobody has (sharing audit #7; the app's card, deeper audit B1).
    static func abandon(_ attempt: InviteAttempt?, of payload: TimerPayload) {
        guard let attempt else { return }
        abandonInvite(attempt.participantID, of: payload)
        Task {
            if case .link(_, let participantID) = await attempt.outcome(timeout: 60) {
                _ = await withdraw(participantID, from: payload)
                return
            }
            let found = await withTimeout(10) { await inviteLink(for: payload, participantID: attempt.participantID) }
            if case .link? = found {
                _ = await withdraw(attempt.participantID, from: payload)
            }
        }
    }

    /// A send gave up on this invite: noted at once (the extension may end before it
    /// lands), then cancelled once it's in the share (`reconcile` also cancels it).
    static func abandonInvite(_ participantID: String, of payload: TimerPayload, now: Date = Date()) {
        MemoryStore.update(payload.id) { memory in
            memory.abandoned[participantID] = now.timeIntervalSince1970
            memory.pendingInvites[participantID] = nil
        }
    }

    /// Removes a person, or cancels an invite nobody used. Their link stops working.
    /// `.gone`: already off the share (left, cancelled elsewhere): nothing to show (O3).
    static func remove(_ participantID: String, from payload: TimerPayload) async -> Answer {
        let change = await modifyShare(payload) { share in
            guard let participant = share.participants.first(where: { $0.participantID == participantID }) else { return false }
            share.removeParticipant(participant)
            return true
        }
        switch change {
        case .saved:
            MemoryStore.update(payload.id) { memory in
                memory.labels[participantID] = nil
                memory.joined[participantID] = nil
                memory.lastAccess[participantID] = nil
            }
            return .done
        case .nothing: return .gone
        case .failed: return .failed
        }
    }

    /// An invite never sent (a deleted bubble, Cancel, nothing picked in the share
    /// sheet) is taken back; when it was the share's only person, the share goes too, or
    /// the timer read as shared with nobody on it ("Delete for Everyone", "You share",
    /// no first-invite card; re-audit, sync #2).
    static func withdraw(_ participantID: String, from payload: TimerPayload) async -> Bool {
        let saved = await modifyShare(payload) { share in
            guard let participant = share.participants.first(where: { $0.participantID == participantID }) else { return false }
            share.removeParticipant(participant)
            return true
        }.share
        guard let saved else { return false }
        MemoryStore.update(payload.id) { memory in memory = withdrawn(participantID, from: memory) }
        if Self.leftEmpty(saved, memory: ShareInviteMemoryStore.get(payload.id)) {
            _ = await stopSharing(payload)
        }
        return true
    }

    /// Pure: what this phone remembers once `participantID` is off the share. Its pending
    /// entry too: left, it kept `leftEmpty` false and an owner-only share stayed (B4).
    static func withdrawn(_ participantID: String, from memory: ShareInviteMemory) -> ShareInviteMemory {
        var memory = memory
        memory.labels[participantID] = nil
        memory.joined[participantID] = nil
        memory.lastAccess[participantID] = nil
        memory.pendingInvites[participantID] = nil
        memory.abandoned[participantID] = nil
        return memory
    }

    /// Pure: nobody on the share but its owner, nobody asking, and nothing this phone
    /// remembers about it (an invite still being made, a "Removed it" row).
    static func leftEmpty(_ share: CKShare, memory: ShareInviteMemory) -> Bool {
        share.participants.allSatisfy { $0.role == .owner } && share.requesters.isEmpty
            && memory.labels.isEmpty && memory.pendingInvites.isEmpty && memory.joined.isEmpty && memory.removed.isEmpty
    }

    /// Clears a "Removed it" row (its invite is already cancelled).
    static func forgetRemoved(_ participantID: String, in timerID: String) {
        MemoryStore.update(timerID) { memory in
            memory.removed[participantID] = nil
            memory.labels[participantID] = nil
            memory.lastAccess[participantID] = nil
        }
        notifyChanged(timerID)
    }

    /// What answering someone asking to join came to.
    enum Answer: Equatable {
        case done
        /// Nothing to answer: they were answered already (another device, People), took it
        /// back, or the timer isn't shared any more. iCloud did respond.
        case gone
        case failed
    }

    /// Whether answering from the alert should say it couldn't (timed out: nil).
    static func answerNeedsRetryNotice(_ answer: Answer?) -> Bool {
        answer == nil || answer == .failed
    }

    /// Lets someone who asked to join in, with `access`.
    static func approve(_ wanted: String, access: CloudSyncController.ShareAccess, in payload: TimerPayload) async -> Answer {
        guard let link = CloudLinkStore.get(timerID: payload.id), link.isOwner else { return .gone }
        let found: CKShare?
        do {
            found = try await ownerRecordAndShare(link).1
        } catch let error as CKError where error.code == .unknownItem {
            return .gone
        } catch {
            return .failed
        }
        guard let share = found, let requester = share.requesters.first(where: { requesterID($0) == wanted }) else { return .gone }
        let participant: CKShare.Participant? = await withCheckedContinuation { continuation in
            let operation = CKFetchShareParticipantsOperation(userIdentityLookupInfos: [requester.participantLookupInfo])
            var found: CKShare.Participant?
            operation.perShareParticipantResultBlock = { _, result in if case .success(let value) = result { found = value } }
            operation.fetchShareParticipantsResultBlock = { _ in continuation.resume(returning: found) }
            CloudSyncController.container.add(operation)
        }
        guard let participant else { return .failed }
        participant.permission = access.permission
        switch await modifyShare(payload, { share in
            share.addParticipant(participant)
            return true
        }) {
        case .saved: return .done
        case .nothing: return .gone
        case .failed: return .failed
        }
    }

    static func deny(_ wanted: String, in payload: TimerPayload) async -> Answer {
        switch await modifyShare(payload, { share in
            let matching = share.requesters.filter { requesterID($0) == wanted }
            guard !matching.isEmpty else { return false }
            share.denyRequesters(matching)
            return true
        }) {
        case .saved: return .done
        case .nothing: return .gone
        case .failed: return .failed
        }
    }

    /// An "everyone on the link" share becomes invites. Everyone on it loses the timer
    /// until invited again, and the old link stops working (CloudKit removes public
    /// members when the public permission becomes none).
    static func switchToInvites(_ payload: TimerPayload) async -> Bool {
        let saved = await modifyShare(payload) { share in
            share.publicPermission = .none
            share.allowsAccessRequests = true
            return true
        }.share
        if saved != nil {
            CloudLinkStore.setShareURL(nil, timerID: payload.id)
            CloudLinkStore.setShareViewOnly(false, timerID: payload.id)
        }
        return saved != nil
    }

    /// The owner's pull saw this share change (someone joined, left or asked): cancel
    /// the invites of people who left, so their links stop working even if the owner
    /// never opens the sheet. Installed as `CloudSyncController.ownerShareChanged` by the
    /// app and Messages (this file isn't in the notification service).
    static func ownerShareChanged(_ share: CKShare) {
        guard share.publicPermission == .none,
              let link = CloudLinkStore.all().values.first(where: { $0.isOwner && $0.shareRecordName == share.recordID.recordName })
        else { return }
        // Announce first: `mode(of:)` waits on iCloud, and a process woken in the
        // background may not live that long.
        announceAccessRequests()
        Task {
            _ = await mode(of: share, timerID: link.timerID)
            notifyChanged(link.timerID)
            announceAccessRequests()
        }
    }

    /// Reads this person's per-person shares directly and announces anyone asking to
    /// join who wasn't announced yet. Pulls only see a share when its change reaches this
    /// phone's change feed, and iCloud's push for a request often doesn't arrive (0 of 3
    /// within 90 s, 2026-12-10); this runs when the app opens or comes to the front, so a
    /// request shows up then at the latest.
    static func checkForRequests() async {
        let links = CloudLinkStore.all().values.filter { $0.isOwner && $0.shareRecordName != nil }
        guard !links.isEmpty else { return }
        let ids = links.compactMap { link in
            link.shareRecordName.map { CKRecord.ID(recordName: $0, zoneID: CKRecordZone.ID(zoneName: link.zoneName, ownerName: link.zoneOwnerName)) }
        }
        guard let results = try? await database.records(for: ids) else { return }
        let timerFor = Dictionary(links.compactMap { link in link.shareRecordName.map { ($0, link.timerID) } }, uniquingKeysWith: { a, _ in a })
        for case .success(let record) in results.values {
            guard let share = record as? CKShare else { continue }
            CloudSyncController.collectAccessRequests(share)
            // The Shared tab's "asks to join · Review" row too: when this read is the only
            // one that saw a request (iCloud's push didn't come), the row never showed
            // and a dismissed alert left only People to find it (deeper audit O6).
            if share.publicPermission == .none, let timerID = timerFor[share.recordID.recordName] {
                rememberSummary(of: share, timerID: timerID)
                notifyChanged(timerID)
            }
        }
        announceAccessRequests()
    }

    /// A request alert was tapped: ContentView opens this timer's share sheet (People).
    /// Kept for a cold launch, before ContentView listens.
    nonisolated(unsafe) static var openPeopleFor: String?
    static let openPeopleRequested = Notification.Name("SharedTimerOpenPeople")

    /// One alert per person asking to join, with Let Them View / Change / Don't Allow.
    static func announceAccessRequests() {
        for item in CloudSyncController.takeAccessRequestAnnouncements() {
            let content = UNMutableNotificationContent()
            NotificationScheduler.fillAccessRequest(content, label: item.label, name: item.name, timerID: item.timerID, requesterID: item.requesterID)
            content.sound = .default
            let request = UNNotificationRequest(identifier: "access-request-\(item.timerID)-\(item.requesterID)", content: content, trigger: nil)
            UNUserNotificationCenter.current().add(request)
        }
    }

    /// The owner's answer from the alert's buttons (AppDelegate).
    static func answerFromAlert(timerID: String, requesterID: String, action: String) async {
        guard let payload = TimerStore.loadAll().first(where: { $0.id == timerID }) else { return }
        let answer: Answer?
        switch action {
        case "ACCESS_VIEW": answer = await withTimeout(20) { await approve(requesterID, access: .viewOnly, in: payload) }
        case "ACCESS_CHANGE": answer = await withTimeout(20) { await approve(requesterID, access: .canChange, in: payload) }
        case "ACCESS_DENY": answer = await withTimeout(20) { await deny(requesterID, in: payload) }
        default: return
        }
        // Answered elsewhere, withdrawn or no longer shared: iCloud did respond, and
        // there's nothing left to answer.
        guard answerNeedsRetryNotice(answer) else { return }
        // Already announced, so it won't alert again: say so, and where to answer.
        let content = UNMutableNotificationContent()
        content.title = payload.label
        content.body = String(localized: "Couldn't answer the request: iCloud didn't respond. Open People to try again.")
        content.userInfo["timerID"] = timerID
        content.userInfo["openPeople"] = true
        content.threadIdentifier = timerID
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "access-request-failed-\(timerID)-\(requesterID)", content: content, trigger: nil))
    }

    /// Stops sharing: deletes the share (the record stays, synced only), so everyone on
    /// it loses the timer and every link stops working.
    static func stopSharing(_ payload: TimerPayload) async -> Bool {
        guard let link = CloudLinkStore.get(timerID: payload.id), link.isOwner else { return false }
        let found: CKShare?
        do {
            found = try await ownerRecordAndShare(link).1
        } catch let error as CKError where error.code == .unknownItem {
            // The record is gone (deleted on another device): nothing is shared any
            // more. "Nothing changed" was wrong and left the sheet stuck (O3).
            found = nil
        } catch {
            return false
        }
        if let share = found {
            do {
                _ = try await database.modifyRecords(saving: [], deleting: [share.recordID])
            } catch {
                CloudSyncController.log("ShareInvites.stopSharing(\(payload.id)) failed: \(error)")
                return false
            }
        }
        await MainActor.run { CloudSyncController.didStopSharing(timerID: payload.id) }
        return true
    }

    // MARK: - Someone opening a link

    /// Requests to join this phone sent and is waiting on, by timer id, so the timer is
    /// added once the owner lets them in (checked when the app comes to the front).
    enum PendingRequests {
        struct Entry: Codable, Equatable {
            let shareURL: URL
            let label: String
            let ownerName: String?
            let askedAt: Date
        }
        static var defaults = UserDefaults(suiteName: "group.com.lokesh.sharedTimer")
        private static let key = CloudLinkStore.joinRequestsKey
        private static let lock = AppGroupLock("ShareAccessRequests")
        /// Older requests are dropped: the owner said no, or never looked.
        static let lifetime: TimeInterval = 14 * 24 * 3600

        static func all(now: Date = Date()) -> [String: Entry] {
            lock.withLock {
                guard let data = defaults?.data(forKey: key),
                      let entries = try? JSONDecoder().decode([String: Entry].self, from: data) else { return [:] }
                return entries.filter { now.timeIntervalSince($0.value.askedAt) < lifetime }
            }
        }

        /// Accepts being retried now (in this process). The app checks on appear and on
        /// coming to the front, and both run at launch: each request is retried once.
        nonisolated(unsafe) private static var retrying: Set<String> = []

        /// Claims the retry of one request's accept; false while one is running.
        static func beginRetry(timerID: String) -> Bool {
            lock.withLock { retrying.insert(timerID).inserted }
        }

        static func endRetry(timerID: String) {
            lock.withLock { _ = retrying.remove(timerID) }
        }

        /// Another Apple ID signed in: the old account's requests would be retried as
        /// the new one, asking owners to let in someone who never asked.
        static func removeAll() {
            lock.withLock { defaults?.removeObject(forKey: key) }
        }

        /// Stop Waiting: the request is forgotten and the moment is noted, so a retry
        /// already running doesn't add the timer (an expiry or an account change isn't
        /// Stop Waiting).
        private static let stoppedKey = "shareAccessRequestsStopped.v1"
        static func stopWaiting(timerID: String, now: Date = Date()) {
            set(nil, timerID: timerID)
            lock.withLock {
                var stopped = (defaults?.dictionary(forKey: stoppedKey) as? [String: Double]) ?? [:]
                stopped = stopped.filter { now.timeIntervalSince1970 - $0.value < lifetime }
                stopped[timerID] = now.timeIntervalSince1970
                defaults?.set(stopped, forKey: stoppedKey)
            }
        }

        /// Whether Stop Waiting was tapped for this timer within the request lifetime (two
        /// weeks): an older mark no longer says anything about a join (deeper audit P3).
        static func stoppedWaitingRecently(timerID: String, now: Date = Date()) -> Bool {
            stoppedWaiting(timerID: timerID, since: now.addingTimeInterval(-lifetime))
        }

        /// Whether Stop Waiting was tapped for this timer at or after `date`.
        static func stoppedWaiting(timerID: String, since date: Date) -> Bool {
            lock.withLock {
                guard let at = (defaults?.dictionary(forKey: stoppedKey) as? [String: Double])?[timerID] else { return false }
                return at >= date.timeIntervalSince1970
            }
        }

        static func set(_ entry: Entry?, timerID: String) {
            lock.withLock {
                var entries = (defaults?.data(forKey: key)).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
                entries[timerID] = entry
                if let data = try? JSONEncoder().encode(entries) { defaults?.set(data, forKey: key) }
                // Asked again: an earlier Stop Waiting no longer applies, or a slow retry
                // of the first ask left the share this ask joined (re-audit, sync #3).
                if entry != nil, var stopped = defaults?.dictionary(forKey: stoppedKey) as? [String: Double],
                   stopped.removeValue(forKey: timerID) != nil {
                    defaults?.set(stopped, forKey: stoppedKey)
                }
            }
        }
    }

    /// Asks the owner to let this account in (a used invite, or the share's plain link).
    /// CloudKit doesn't say whether the share exists, so true means the request was sent.
    static func requestAccess(_ shareURL: URL) async -> Bool {
        await withCheckedContinuation { continuation in
            let operation = CKShareRequestAccessOperation(shareURLs: [shareURL])
            var ok = false
            operation.perShareAccessRequestResultBlock = { _, result in
                if case .success = result { ok = true }
                if case .failure(let error) = result { CloudSyncController.log("requestAccess failed: \(error)") }
            }
            operation.shareAccessRequestResultBlock = { _ in continuation.resume(returning: ok) }
            CloudSyncController.container.add(operation)
        }
    }
}
