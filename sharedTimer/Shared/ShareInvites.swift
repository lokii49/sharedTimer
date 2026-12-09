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

enum ShareInvites {

    // MARK: - What the owner sees (pure)

    enum Status: Equatable {
        case owner, notOpened, opened, removed, asked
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
    struct Member: Equatable {
        let id: String
        let isOwner: Bool
        let accepted: Bool
        let access: CloudSyncController.ShareAccess?
        let name: String?
    }

    struct Requester: Equatable {
        let id: String
        let name: String?
    }

    /// This phone's memory of one timer's invites: the names typed when inviting and who
    /// has joined. iCloud turns a member who left back into an unused invite, so "Removed
    /// it" is only known here. Never synced: the owner's other devices don't show these.
    struct Memory: Codable, Equatable {
        var labels: [String: String] = [:]
        /// participantID → their name (or label) when last seen joined.
        var joined: [String: String] = [:]
        /// participantID → who to show as "Removed it", until the owner invites again or clears it.
        var removed: [String: String] = [:]
        /// participantID → what they could do, so "Invite Again" offers the same.
        var lastAccess: [String: String] = [:]

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            labels = (try? c.decodeIfPresent([String: String].self, forKey: .labels)) ?? [:]
            joined = (try? c.decodeIfPresent([String: String].self, forKey: .joined)) ?? [:]
            removed = (try? c.decodeIfPresent([String: String].self, forKey: .removed)) ?? [:]
            lastAccess = (try? c.decodeIfPresent([String: String].self, forKey: .lastAccess)) ?? [:]
        }
    }

    struct Reconciled: Equatable {
        let people: [Person]
        let memory: Memory
        /// Invites to cancel: members who left. Their link would otherwise let anyone
        /// holding it join again.
        let toRevoke: [String]
    }

    /// The People list from the share's members, its requesters and this phone's memory.
    /// Order: the owner, then members as CloudKit lists them, then removed, then asking.
    static func reconcile(members: [Member], requesters: [Requester], memory: Memory) -> Reconciled {
        var memory = memory
        var people: [Person] = []
        var toRevoke: [String] = []
        for member in members where member.isOwner {
            people.append(Person(id: member.id, name: member.name, label: nil, status: .owner, access: nil))
        }
        for member in members where !member.isOwner {
            let label = memory.labels[member.id]
            if let access = member.access { memory.lastAccess[member.id] = access == .viewOnly ? "view" : "change" }
            if member.accepted {
                memory.joined[member.id] = member.name ?? label ?? memory.joined[member.id] ?? ""
                memory.removed[member.id] = nil
                people.append(Person(id: member.id, name: member.name, label: label, status: .opened, access: member.access))
            } else if let who = memory.joined[member.id] {
                // Joined before and unused again: they removed it.
                memory.removed[member.id] = who.isEmpty ? (label ?? "") : who
                memory.joined[member.id] = nil
                toRevoke.append(member.id)
            } else if memory.removed[member.id] != nil {
                // Left earlier and the cancel didn't land yet: try again.
                toRevoke.append(member.id)
            } else {
                people.append(Person(id: member.id, name: nil, label: label, status: .notOpened, access: member.access))
            }
        }
        let present = Set(members.map(\.id))
        // Joined people gone from the share: the owner removed them (here or on another device).
        for id in memory.joined.keys where !present.contains(id) { memory.joined[id] = nil }
        for (id, who) in memory.removed.sorted(by: { $0.key < $1.key }) {
            people.append(Person(id: id, name: who.isEmpty ? nil : who, label: memory.labels[id], status: .removed, access: nil))
        }
        for requester in requesters {
            people.append(Person(id: "request:" + requester.id, name: requester.name, label: nil, status: .asked, access: nil))
        }
        for id in memory.labels.keys where !present.contains(id) && memory.removed[id] == nil { memory.labels[id] = nil }
        for id in memory.lastAccess.keys where !present.contains(id) && memory.removed[id] == nil { memory.lastAccess[id] = nil }
        return Reconciled(people: people, memory: memory, toRevoke: toRevoke)
    }

    /// What the owner's sheet shows.
    enum Mode: Equatable {
        /// Not shared yet (or shared and then stopped): the first invite creates the share.
        case notShared
        /// A share from before invites: one permission for everyone on the link.
        case everyone(access: CloudSyncController.ShareAccess?, joined: Int)
        case invites([Person])
    }

    // MARK: - This phone's memory

    enum MemoryStore {
        static var defaults = UserDefaults(suiteName: "group.com.lokesh.sharedTimer")
        private static let key = "shareInviteMemory.v1"
        private static let lock = NSLock()

        private static func all() -> [String: Memory] {
            guard let data = defaults?.data(forKey: key) else { return [:] }
            return (try? JSONDecoder().decode([String: Memory].self, from: data)) ?? [:]
        }

        static func get(_ timerID: String) -> Memory {
            lock.withLock { all()[timerID] ?? Memory() }
        }

        static func update(_ timerID: String, _ change: (inout Memory) -> Void) {
            lock.withLock {
                var everything = all()
                var memory = everything[timerID] ?? Memory()
                change(&memory)
                everything[timerID] = memory == Memory() ? nil : memory
                if let data = try? JSONEncoder().encode(everything) { defaults?.set(data, forKey: key) }
            }
        }

        static func remove(_ timerID: String) {
            update(timerID) { $0 = Memory() }
        }
    }

    // MARK: - From CloudKit

    static func members(of share: CKShare) -> [Member] {
        share.participants.compactMap { participant in
            guard participant.acceptanceStatus != .removed else { return nil }
            let name = participant.userIdentity.nameComponents
                .map { PersonNameComponentsFormatter.localizedString(from: $0, style: .default) }
                .flatMap { $0.isEmpty ? nil : $0 }
            return Member(id: participant.participantID,
                          isOwner: participant.role == .owner,
                          accepted: participant.acceptanceStatus == .accepted,
                          access: CloudSyncController.ShareAccess(participant.permission),
                          name: name)
        }
    }

    static func requesterID(_ requester: CKShare.AccessRequester) -> String {
        let info = requester.participantLookupInfo
        return info.userRecordID?.recordName ?? info.emailAddress ?? info.phoneNumber ?? requester.userIdentity.userRecordID?.recordName ?? ""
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

    /// The owner's view of a timer's sharing. nil: iCloud didn't answer.
    /// Cancels the invites of people who left (see `reconcile`), so their links stop working.
    static func load(for payload: TimerPayload) async -> Mode? {
        guard let link = CloudLinkStore.get(timerID: payload.id) else { return .notShared }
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

    private static func mode(of share: CKShare, timerID: String) async -> Mode {
        if share.publicPermission != .none {
            let joined = share.participants.filter { $0.role != .owner && $0.acceptanceStatus == .accepted }.count
            return .everyone(access: CloudSyncController.ShareAccess(share.publicPermission), joined: joined)
        }
        let result = reconcile(members: members(of: share), requesters: requesters(of: share), memory: MemoryStore.get(timerID))
        MemoryStore.update(timerID) { $0 = result.memory }
        if !result.toRevoke.isEmpty {
            for participant in share.participants where result.toRevoke.contains(participant.participantID) {
                share.removeParticipant(participant)
            }
            _ = await save(share)
        }
        return .invites(result.people)
    }

    /// Saves the owner's share; nil on failure (a conflict included: the caller re-reads).
    private static func save(_ share: CKShare, extra: [CKRecord] = []) async -> CKShare? {
        do {
            let (saved, _) = try await database.modifyRecords(saving: extra + [share], deleting: [],
                                                              savePolicy: extra.isEmpty ? .ifServerRecordUnchanged : .changedKeys)
            for record in extra { if case .success(let savedRecord)? = saved[record.recordID] { CloudSyncController.SyncBase.store(savedRecord, timerID: record.recordID.recordName) } }
            switch saved[share.recordID] {
            case .success(let record)?: return record as? CKShare
            case .failure(let error)?: CloudSyncController.log("ShareInvites.save share failed: \(error)"); return nil
            case nil: return nil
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

    /// Runs `change` on the owner's current share and saves it, once more from a fresh
    /// read if someone else saved it in between.
    private static func modifyShare(_ payload: TimerPayload, _ change: (CKShare) -> Bool) async -> CKShare? {
        guard let link = CloudLinkStore.get(timerID: payload.id), link.isOwner else { return nil }
        for _ in 0..<2 {
            guard let (_, found) = try? await ownerRecordAndShare(link), let share = found else { return nil }
            guard change(share) else { return nil }
            if let saved = await save(share) { notifyChanged(payload.id); return saved }
        }
        return nil
    }

    /// Creates one invite link for one person, with `access`. Creates the record and a
    /// private share in the same save when the timer isn't shared yet. nil: iCloud didn't
    /// answer, or the timer has an "everyone on the link" share (switch it first).
    /// Only an explicit Send calls this: opening a sheet never creates an invite.
    static func createInvite(for payload: TimerPayload, access: CloudSyncController.ShareAccess, label: String?) async -> URL? {
        let invite = CKShare.Participant.oneTimeURLParticipant()
        invite.permission = access.permission
        let saved: CKShare?
        if let link = CloudLinkStore.get(timerID: payload.id) {
            guard link.isOwner else { return nil }
            guard let (record, found) = try? await ownerRecordAndShare(link) else { return nil }
            if let found {
                guard found.publicPermission == .none else { return nil }
                saved = await modifyShare(payload) { share in
                    share.addParticipant(invite)
                    return true
                }
            } else {
                let share = newPrivateShare(for: record, label: payload.label)
                share.addParticipant(invite)
                saved = await save(share, extra: [record])
                if let saved { CloudLinkStore.update(timerID: payload.id) { linkWithShare($0, saved) } }
            }
        } else {
            guard await withCheckedContinuation({ continuation in CloudSyncController.ensureZoneExists { continuation.resume(returning: $0) } }) else { return nil }
            let zoneID = CKRecordZone.ID(zoneName: CloudSyncController.zoneName, ownerName: CKCurrentUserDefaultName)
            let record = CKRecord(recordType: CloudSyncController.recordType, recordID: CKRecord.ID(recordName: payload.id, zoneID: zoneID))
            CloudSyncController.applyFields(from: payload, to: record)
            CloudSyncController.applyAttribution(action: "created", to: record)
            let share = newPrivateShare(for: record, label: payload.label)
            share.addParticipant(invite)
            saved = await save(share, extra: [record])
            if let saved {
                CloudLinkStore.clearLeft(timerID: payload.id)
                CloudLinkStore.set(CloudLink(timerID: payload.id, recordName: payload.id, zoneName: CloudSyncController.zoneName,
                                             zoneOwnerName: CKCurrentUserDefaultName, isOwner: true, shareRecordName: saved.recordID.recordName))
            }
        }
        guard let saved, let url = saved.oneTimeURL(for: invite.participantID) else { return nil }
        let typed = label?.trimmingCharacters(in: .whitespacesAndNewlines)
        MemoryStore.update(payload.id) { memory in
            if let typed, !typed.isEmpty { memory.labels[invite.participantID] = typed }
            memory.lastAccess[invite.participantID] = access == .viewOnly ? "view" : "change"
        }
        notifyChanged(payload.id)
        return url
    }

    private static func linkWithShare(_ link: CloudLink, _ share: CKShare) -> CloudLink {
        CloudLink(timerID: link.timerID, recordName: link.recordName, zoneName: link.zoneName,
                  zoneOwnerName: link.zoneOwnerName, isOwner: link.isOwner, shareRecordName: share.recordID.recordName)
    }

    /// The link of an invite nobody has used yet, to send it again. nil once it's claimed.
    static func inviteURL(for payload: TimerPayload, participantID: String) async -> URL? {
        guard let link = CloudLinkStore.get(timerID: payload.id), link.isOwner,
              let (_, found) = try? await ownerRecordAndShare(link), let share = found,
              let participant = share.participants.first(where: { $0.participantID == participantID }),
              participant.acceptanceStatus == .pending else { return nil }
        return share.oneTimeURL(for: participantID)
    }

    /// Switches what one person can do. They see it at once.
    static func setAccess(_ access: CloudSyncController.ShareAccess, for participantID: String, in payload: TimerPayload) async -> Bool {
        let saved = await modifyShare(payload) { share in
            guard let participant = share.participants.first(where: { $0.participantID == participantID }) else { return false }
            participant.permission = access.permission
            return true
        }
        if saved != nil { MemoryStore.update(payload.id) { $0.lastAccess[participantID] = access == .viewOnly ? "view" : "change" } }
        return saved != nil
    }

    /// Removes a person, or cancels an invite nobody used. Their link stops working.
    static func remove(_ participantID: String, from payload: TimerPayload) async -> Bool {
        let saved = await modifyShare(payload) { share in
            guard let participant = share.participants.first(where: { $0.participantID == participantID }) else { return false }
            share.removeParticipant(participant)
            return true
        }
        if saved != nil {
            MemoryStore.update(payload.id) { memory in
                memory.labels[participantID] = nil
                memory.joined[participantID] = nil
                memory.lastAccess[participantID] = nil
            }
        }
        return saved != nil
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

    /// Lets someone who asked to join in, with `access`.
    static func approve(_ wanted: String, access: CloudSyncController.ShareAccess, in payload: TimerPayload) async -> Bool {
        guard let link = CloudLinkStore.get(timerID: payload.id), link.isOwner,
              let (_, found) = try? await ownerRecordAndShare(link), let share = found,
              let requester = share.requesters.first(where: { requesterID($0) == wanted }) else { return false }
        let participant: CKShare.Participant? = await withCheckedContinuation { continuation in
            let operation = CKFetchShareParticipantsOperation(userIdentityLookupInfos: [requester.participantLookupInfo])
            var found: CKShare.Participant?
            operation.perShareParticipantResultBlock = { _, result in if case .success(let value) = result { found = value } }
            operation.fetchShareParticipantsResultBlock = { _ in continuation.resume(returning: found) }
            CloudSyncController.container.add(operation)
        }
        guard let participant else { return false }
        participant.permission = access.permission
        return await modifyShare(payload) { share in
            share.addParticipant(participant)
            return true
        } != nil
    }

    static func deny(_ wanted: String, in payload: TimerPayload) async -> Bool {
        await modifyShare(payload) { share in
            let matching = share.requesters.filter { requesterID($0) == wanted }
            guard !matching.isEmpty else { return false }
            share.denyRequesters(matching)
            return true
        } != nil
    }

    /// An "everyone on the link" share becomes invites. Everyone on it loses the timer
    /// until invited again, and the old link stops working (CloudKit removes public
    /// members when the public permission becomes none).
    static func switchToInvites(_ payload: TimerPayload) async -> Bool {
        let saved = await modifyShare(payload) { share in
            share.publicPermission = .none
            share.allowsAccessRequests = true
            return true
        }
        if saved != nil {
            CloudLinkStore.setShareURL(nil, timerID: payload.id)
            CloudLinkStore.setShareViewOnly(false, timerID: payload.id)
        }
        return saved != nil
    }

    // MARK: - Someone opening a link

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
