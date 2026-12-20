//
//  TwoDeviceClashTests.swift
//  sharedTimerTests
//
//  Two phones on different iCloud accounts change one shared timer at the same moment,
//  against real CloudKit (development environment). Skipped unless a role is passed in
//  the environment (`TEST_RUNNER_CLASH_ROLE=…` on the xcodebuild command line):
//
//    setup   (owner phone)        creates the timer + a read-write share, prints its URL
//    join    (participant phone)  accepts that share (CLASH_SHARE_URL)
//    race    (both, together)     CLASH_TIMER_ID, CLASH_T0 (epoch s), CLASH_ACTION
//                                 (pause | extend), CLASH_ROUNDS, CLASH_RESET=1 on the owner
//    cleanup (both)               owner deletes the record; participant leaves
//    solo / forced / stale / pullpath / viewonly (one phone)  see each function; each ends with `purge`
//    CLASH_ACCESS=viewonly on `setup` creates a view-only share instead: `join` should
//    then print readOnly=true.
//
//  Per-person invites spike (private share + one-time URL participants, iOS 18+):
//    invite-setup  (owner)        private share, one view-only + one can-change invite;
//                                 prints both links and the timer id
//    invite-join   (participant)  accepts CLASH_SHARE_URL, prints its permission, tries a write
//    invite-peek   (participant)  only reads CLASH_SHARE_URL's metadata, never accepts (L4:
//                                 an offer closed with Not Now, or an accept that failed)
//    invite-status (owner)        CLASH_TIMER_ID: every participant's role/permission/status/name
//    invite-flip   (owner)        CLASH_TIMER_ID, CLASH_PERMISSION=ro|rw for accepted people
//    invite-check  (participant)  CLASH_TIMER_ID: permission now + a write attempt
//    invite-leave  (participant)  CLASH_TIMER_ID: deletes the share from its shared db (Remove Me)
//    invite-revoke (owner)        CLASH_TIMER_ID: removes every non-owner participant not accepted
//    invite-remove (owner)        CLASH_TIMER_ID: removes every accepted non-owner participant
//    invite-request (participant) asks to join CLASH_SHARE_URL (iOS 26 access requests)
//    invite-requests (owner)      CLASH_TIMER_ID, CLASH_DECIDE=list|approve-ro|deny: the requesters
//    invite-mark / invite-changes (owner) saves the zone's change token / lists what changed since
//  The app's own layer (ShareInvites), owner side:
//    layer-setup   invites on three timers: a new one (ro "Grandma", rw "Sam", a timed-out
//                  one retried), one whose record is missing, and an "everyone" share switched
//    layer-load    CLASH_TIMER_ID: the People list
//    layer-access  CLASH_TIMER_ID CLASH_PERSON CLASH_PERMISSION=ro|rw
//    layer-remove  CLASH_TIMER_ID CLASH_PERSON
//    layer-decide  CLASH_TIMER_ID CLASH_DECIDE=approve-ro|deny (the first person asking)
//    purge on the owner afterwards removes the record.
//    nn-invite     (owner) a view-only invite "Pro" on a new timer, or on CLASH_TIMER_ID
//                  (Invite Again); prints the link the person taps. The 14 Pro's UI test
//                  testDeviceNotNowOnAJoinedInvite then answers the Add sheet (picks 1A, C).
//
//  Each round: the owner resets the record to "running, 30 min left"; both read it;
//  at T the owner pauses and, 0.3 s later, the participant adds 5 min — each pushing from
//  the copy it read, as two people would. When a phone's save went through the conflict
//  merge, the newest stamp (the extend) must win whole: running, +5 min, "extended".
//

import CloudKit
import UserNotifications
import Foundation
import os
import Testing
@testable import sharedTimer

@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["CLASH_ROLE"] != nil))
struct TwoDeviceClashTests {
    private let env = ProcessInfo.processInfo.environment
    private static let container = CKContainer(identifier: "iCloud.com.lokesh.sharedTimer")

    @Test func clash() async throws {
        switch env["CLASH_ROLE"] {
        case "setup": try await setup()
        case "join": try await join()
        case "race": try await race()
        case "cleanup": await cleanup()
        case "solo": try await solo()
        case "forced": try await forced()
        case "purge": await purge()
        case "stale": try await stale()
        case "pullpath": try await pullpath()
        case "viewonly": try await viewonly()
        case "invite-setup": try await inviteSetup()
        case "invite-join": try await inviteJoin()
        case "invite-peek": try await invitePeek()
        case "invite-status": try await inviteStatus()
        case "invite-flip": try await inviteFlip()
        case "invite-check": try await inviteCheck()
        case "invite-leave": try await inviteLeave()
        case "invite-revoke": try await inviteRevoke(accepted: false)
        case "invite-remove": try await inviteRevoke(accepted: true)
        case "invite-request": await inviteRequest()
        case "invite-requests": try await inviteRequests()
        case "invite-mark": await inviteChanges(mark: true)
        case "layer-setup": try await layerSetup()
        case "layer-load": await layerLoad(env["CLASH_TIMER_ID"] ?? "")
        case "layer-access": await layerAccess()
        case "layer-remove": await layerRemove()
        case "layer-decide": await layerDecide()
        case "layer-pull": await layerPull()
        case "layer-delivered": await layerDelivered()
        case "layer-check": await layerCheck()
        case "layer-fresh": try await layerFresh()
        case "layer-accept": await layerAccept()
        case "invite-changes": await inviteChanges(mark: false)
        case "links-check": await linksCheck()
        case "owner-pause": try await ownerPause()
        case "follow": try await follow()
        case "base-join": try await baseJoin()
        case "base-change": try await baseChange()
        case "base-extend": try await baseExtend()
        case "base-join-extend":
            // Join 3 s before the owner's change, extend 2 s after: inside the gap
            // before this phone's first pull writes a base.
            if let t0 = env["CLASH_T0"].flatMap(Double.init) { await sleep(until: Date(timeIntervalSince1970: t0 - 3)) }
            try await baseJoin(); try await baseExtend()
        case "invite-deleted": await inviteDeleted()
        case "refetch-gone": try await refetchGone()
        case "layer-leave": await layerLeave()
        case "link-of": await linkOf()
        case "metadata-only": await metadataOnly()
        case "owed-retry": try await owedRetry()
        case "actor-id": try await actorID()
        case "pull-gate": try await pullGate()
        case "lock-timing": lockTiming()
        case "subs-age": subsAge()
        case "subs-check": try await subsCheck()
        case "s1-gap": try await s1Gap()
        case "actor-read": try await actorRead()
        case "m1-invite": try await m1Invite()
        case "h3-race": try await h3Race()
        case "nn-invite": await nnInvite()
        case "peer-list": try await peerList()
        default: Issue.record("unknown CLASH_ROLE")
        }
    }

    private func setup() async throws {
        await diagnose()
        let payload = TimerPayload(label: "Clash test", duration: 1800, alarmEnabled: false, vibrationEnabled: false)
        let url: URL?
        if env["CLASH_ACCESS"] == "viewonly" {
            let share: CloudSyncController.PreparedShare? = await withCheckedContinuation { continuation in
                CloudSyncController.prepareShare(for: payload, access: .viewOnly, timeout: 60) { continuation.resume(returning: $0) }
            }
            #expect(share?.access == .viewOnly)
            url = share?.url
        } else {
            url = await withCheckedContinuation { continuation in
                CloudSyncController.prepareShare(for: payload, access: .canChange, timeout: 60) { continuation.resume(returning: $0?.url) }
            }
        }
        print("CLASH_SETUP url=\(url?.absoluteString ?? "nil") id=\(payload.id)")
        #expect(url != nil)
        #expect(CloudLinkStore.get(timerID: payload.id)?.isOwner == true)
    }

    private func join() async throws {
        await diagnose()
        let url = try #require(env["CLASH_SHARE_URL"].flatMap(URL.init(string:)))
        let accepted: TimerPayload? = await withCheckedContinuation { continuation in
            CloudSyncController.acceptShare(from: url) { continuation.resume(returning: $0) }
        }
        let link = accepted.flatMap { CloudLinkStore.get(timerID: $0.id) }
        print("CLASH_JOIN id=\(accepted?.id ?? "nil") participant=\(link.map { !$0.isOwner } ?? false) readOnly=\(accepted.map { TimerStore.isReadOnly(id: $0.id) } ?? true)")
        #expect(link?.isOwner == false)
    }

    private func race() async throws {
        let id = try #require(env["CLASH_TIMER_ID"])
        let t0 = try #require(env["CLASH_T0"].flatMap(Double.init))
        let action = try #require(env["CLASH_ACTION"])
        let rounds = Int(env["CLASH_ROUNDS"] ?? "") ?? 5
        let resets = env["CLASH_RESET"] == "1"
        let link = try #require(CloudLinkStore.get(timerID: id))
        for round in 0..<rounds {
            let t = Date(timeIntervalSince1970: t0 + Double(round) * 30)
            if resets {
                await sleep(until: t.addingTimeInterval(-12))
                let base = TimerPayload(id: id, label: "Clash test", endDate: t.addingTimeInterval(1800), duration: 1800,
                                        alarmEnabled: false, vibrationEnabled: false, updatedAt: t.addingTimeInterval(-12))
                await CloudSyncController.pushUpAwaiting(base, action: "updated")
            }
            await sleep(until: t.addingTimeInterval(-5))
            let local = try #require(await serverPayload(link), "round \(round): read before the clash")
            await sleep(until: action == "extend" ? t.addingTimeInterval(0.3) : t)
            let mine = action == "extend" ? local.extended(by: 300) : local.paused(at: Date())
            let before = CloudSyncController.conflictMerges.withLock { $0 }
            await CloudSyncController.pushUpAwaiting(mine, action: action == "extend" ? "extended" : "paused")
            let merged = CloudSyncController.conflictMerges.withLock { $0 } > before
            await sleep(until: t.addingTimeInterval(12))
            let (final, actor) = try #require(await serverState(link), "round \(round): read after the clash")
            let offset = Int((final.endDate.timeIntervalSince(t) - 1800).rounded())
            print("CLASH_ROUND \(round) role=\(action) merged=\(merged) paused=\(final.isPaused) endOffset=\(offset)s stamp=\(final.updatedAt?.timeIntervalSince(t) ?? .nan) last=\(actor?.action ?? "nil")")
            if merged {
                #expect(!final.isPaused, "round \(round): a merged clash must keep the newest change (the extend)")
                #expect(abs(offset - 300) <= 1, "round \(round): +5 min kept")
                #expect(actor?.action == "extended", "round \(round): attribution names the change that won")
            }
        }
    }

    /// One phone, real iCloud: each round both writes start at the same instant from the
    /// same fresh read (as two phones would), so one of them hits a real server conflict;
    /// over the rounds either may save first. The extend carries the newer stamp and must
    /// win whole whichever order the server saw.
    private func solo() async throws {
        await diagnose()
        let rounds = Int(env["CLASH_ROUNDS"] ?? "") ?? 6
        let seed = TimerPayload(label: "Clash test", duration: 1800, alarmEnabled: false, vibrationEnabled: false)
        let url: URL? = await withCheckedContinuation { continuation in
            CloudSyncController.prepareShare(for: seed, access: .canChange, timeout: 60) { continuation.resume(returning: $0?.url) }
        }
        let link = try #require(CloudLinkStore.get(timerID: seed.id), "record created (share url \(url?.absoluteString ?? "nil"))")
        var mergedRounds = 0
        for round in 0..<rounds {
            let t = Date().addingTimeInterval(8)
            let base = TimerPayload(id: seed.id, label: "Clash test", endDate: t.addingTimeInterval(1800), duration: 1800,
                                    alarmEnabled: false, vibrationEnabled: false, updatedAt: Date())
            await CloudSyncController.pushUpAwaiting(base, action: "updated")
            await sleep(until: t.addingTimeInterval(-3))
            let read = try #require(await serverPayload(link), "round \(round): fresh read")
            await sleep(until: t)
            let pause = read.paused(at: t)
            var extend = read.extended(by: 300)
            extend.updatedAt = t.addingTimeInterval(0.3)
            let before = CloudSyncController.conflictMerges.withLock { $0 }
            async let a: Void = CloudSyncController.pushUpAwaiting(pause, action: "paused")
            async let b: Void = CloudSyncController.pushUpAwaiting(extend, action: "extended")
            _ = await (a, b)
            let merges = CloudSyncController.conflictMerges.withLock { $0 } - before
            if merges > 0 { mergedRounds += 1 }
            let (final, actor) = try #require(await serverState(link), "round \(round): read after")
            let offset = Int((final.endDate.timeIntervalSince(t) - 1800).rounded())
            print("CLASH_SOLO round=\(round) merges=\(merges) paused=\(final.isPaused) endOffset=\(offset)s stamp=\(final.updatedAt.map { $0.timeIntervalSince(t) } ?? .nan) last=\(actor?.action ?? "nil")")
            if merges > 0 {
                #expect(!final.isPaused, "round \(round): the newest change (extend) wins a merged clash")
                #expect(abs(offset - 300) <= 1, "round \(round): +5 min kept")
                #expect(actor?.action == "extended", "round \(round): attribution names the change that won")
            }
        }
        // Informational: on one phone the two pushes ran one after the other (0 of 6
        // conflicted on 2026-11-27) and the last save won whole — see ROADMAP 1.0.9.
        print("CLASH_SOLO merged \(mergedRounds) of \(rounds) rounds")
        await purge()
    }

    /// A true conflict, forced: two copies of one fetched record saved one after the other
    /// with `.ifServerRecordUnchanged`, in both orders. Checks against the real server that
    /// the second save is refused with the first's record as `serverRecord` and the fetched
    /// copy as `ancestorRecord` (what `merged` assumes), and that the merged save keeps
    /// the newest change (the extend) whole.
    private func forced() async throws {
        await diagnose()
        let seed = TimerPayload(label: "Clash test", duration: 1800, alarmEnabled: false, vibrationEnabled: false)
        _ = await withCheckedContinuation { continuation in
            CloudSyncController.prepareShare(for: seed, access: .canChange, timeout: 60) { continuation.resume(returning: $0?.url) }
        }
        let link = try #require(CloudLinkStore.get(timerID: seed.id), "record created")
        let database = Self.container.privateCloudDatabase
        for pauseFirst in [true, false] {
            let t = Date()
            let base = TimerPayload(id: seed.id, label: "Clash test", endDate: t.addingTimeInterval(1800), duration: 1800,
                                    alarmEnabled: false, vibrationEnabled: false, updatedAt: t.addingTimeInterval(-1))
            await CloudSyncController.pushUpAwaiting(base, action: "updated")
            let fetched = try #require(await record(link))
            let read = try #require(CloudSyncController.makePayload(from: fetched))
            func copy(_ payload: TimerPayload, _ action: String) -> CKRecord {
                let record = fetched.copy() as! CKRecord
                CloudSyncController.applyFields(from: payload, to: record)
                record["lastAction"] = action as CKRecordValue
                return record
            }
            var extendPayload = read.extended(by: 300)
            extendPayload.updatedAt = t.addingTimeInterval(0.3)
            let pause = copy(read.paused(at: t), "paused"), extend = copy(extendPayload, "extended")
            let (first, second) = pauseFirst ? (pause, extend) : (extend, pause)
            let firstResult = try await database.modifyRecords(saving: [first], deleting: [], savePolicy: .ifServerRecordUnchanged).saveResults[first.recordID]
            if case .failure(let error) = firstResult { Issue.record("first save failed: \(error)") }
            let secondResult = try await database.modifyRecords(saving: [second], deleting: [], savePolicy: .ifServerRecordUnchanged).saveResults[second.recordID]
            guard case .failure(let error) = secondResult, let conflict = error as? CKError, conflict.code == .serverRecordChanged,
                  let server = conflict.serverRecord else {
                Issue.record("pauseFirst=\(pauseFirst): the second save was not refused as a conflict: \(String(describing: secondResult))")
                continue
            }
            let ancestorIsFetched = conflict.ancestorRecord?.recordChangeTag == fetched.recordChangeTag
            let merged = CloudSyncController.merged(client: second, ancestor: conflict.ancestorRecord, server: server)
            let mergedResult = try await database.modifyRecords(saving: [merged], deleting: [], savePolicy: .ifServerRecordUnchanged).saveResults[merged.recordID]
            if case .failure(let error) = mergedResult { Issue.record("merged save failed: \(error)") }
            let (final, actor) = try #require(await serverState(link))
            let offset = Int((final.endDate.timeIntervalSince(t) - 1800).rounded())
            print("CLASH_FORCED pauseFirst=\(pauseFirst) ancestorIsFetched=\(ancestorIsFetched) paused=\(final.isPaused) endOffset=\(offset)s last=\(actor?.action ?? "nil")")
            #expect(ancestorIsFetched, "CloudKit's ancestorRecord is the copy this device fetched")
            #expect(!final.isPaused && abs(offset - 300) <= 1, "pauseFirst=\(pauseFirst): the newer extend wins whole")
            #expect(actor?.action == "extended")
        }
        await purge()
    }

    /// N15, one phone, real iCloud. "The other phone" writes straight to the server, so
    /// this phone's sync base never sees it — exactly a second device's change this
    /// phone hasn't pulled yet. Then this phone pushes from its stale copy:
    ///   1. a pause made *before* the other phone's extend → the extend stays, and this
    ///      phone's stored copy takes it;
    ///   2. a pause made *after* another extend → the pause wins whole;
    ///   3. a vibration switch elsewhere + a pause here → both kept.
    private func stale() async throws {
        await diagnose()
        let seed = TimerPayload(label: "Clash test", duration: 1800, alarmEnabled: false, vibrationEnabled: false)
        _ = await withCheckedContinuation { continuation in
            CloudSyncController.prepareShare(for: seed, access: .canChange, timeout: 60) { continuation.resume(returning: $0?.url) }
        }
        let link = try #require(CloudLinkStore.get(timerID: seed.id), "record created")
        defer { print("CLASH_STALE id=\(seed.id)") }

        func resetRunning() async throws -> TimerPayload {
            let running = TimerPayload(id: seed.id, label: "Clash test", endDate: Date().addingTimeInterval(1800), duration: 1800,
                                       alarmEnabled: false, vibrationEnabled: false, updatedAt: Date())
            TimerStore.save(running)
            await CloudSyncController.pushUpAwaiting(running, action: "updated")
            return try #require(await serverPayload(link), "reset read")
        }
        /// The other phone: fetch, change, save — never through this phone's pushUp.
        func otherPhone(_ change: (CKRecord) -> Void, action: String) async throws {
            let record = try #require(await record(link))
            change(record)
            record["updatedAt"] = Date() as CKRecordValue
            record["lastActorName"] = "Other phone" as CKRecordValue
            record["lastAction"] = action as CKRecordValue
            _ = try await Self.container.privateCloudDatabase.modifyRecords(saving: [record], deleting: [], savePolicy: .ifServerRecordUnchanged)
        }

        // 1. Stale pause (stamped before the extend) loses.
        let base1 = try await resetRunning()
        let stalePause = base1.paused(at: Date())
        try await Task.sleep(for: .seconds(1))
        try await otherPhone({ record in (record["endDate"] as? Date).map { record["endDate"] = $0.addingTimeInterval(300) as CKRecordValue } }, action: "extended")
        TimerStore.save(stalePause)  // as the app does: stored first, then pushed
        await CloudSyncController.pushUpAwaiting(stalePause, action: "paused")
        let (after1, actor1) = try #require(await serverState(link))
        print("CLASH_STALE 1 paused=\(after1.isPaused) endOffset=\(Int(after1.endDate.timeIntervalSince(base1.endDate).rounded()))s last=\(actor1?.action ?? "nil")")
        #expect(!after1.isPaused, "the newer extend survives a stale pause")
        #expect(abs(after1.endDate.timeIntervalSince(base1.endDate) - 300) <= 1, "+5 min kept")
        #expect(actor1?.action == "extended")
        let stored1 = TimerStore.loadAll().first { $0.id == seed.id }
        #expect(stored1?.isPaused == false && abs((stored1?.endDate.timeIntervalSince(after1.endDate) ?? 99)) < 1, "this phone took the server copy")

        // 2. A pause stamped after the other phone's extend wins.
        let base2 = try await resetRunning()
        try await otherPhone({ record in (record["endDate"] as? Date).map { record["endDate"] = $0.addingTimeInterval(300) as CKRecordValue } }, action: "extended")
        try await Task.sleep(for: .seconds(1))
        let newerPause = base2.paused(at: Date())
        TimerStore.save(newerPause)  // as the app does: stored first, then pushed
        await CloudSyncController.pushUpAwaiting(newerPause, action: "paused")
        let (after2, actor2) = try #require(await serverState(link))
        print("CLASH_STALE 2 paused=\(after2.isPaused) last=\(actor2?.action ?? "nil")")
        #expect(after2.isPaused, "a newer pause wins")
        #expect(actor2?.action == "paused")

        // 3. Different fields: both survive.
        let base3 = try await resetRunning()
        let pause3 = base3.paused(at: Date())
        try await Task.sleep(for: .seconds(1))
        try await otherPhone({ $0["vibrationEnabled"] = true as CKRecordValue }, action: "edited")
        TimerStore.save(pause3)  // as the app does: stored first, then pushed
        await CloudSyncController.pushUpAwaiting(pause3, action: "paused")
        let (after3, _) = try #require(await serverState(link))
        print("CLASH_STALE 3 paused=\(after3.isPaused) vibration=\(after3.vibrationEnabled)")
        #expect(after3.isPaused, "the pause goes up")
        #expect(after3.vibrationEnabled, "the other phone's switch stays")

        await purge()
    }

    /// Removes every "Clash test" timer this phone holds — records (awaited), links and
    /// stored copies — so nothing from these runs lingers in the person's app.
    /// 1.0.11 sync fixes against real CloudKit, one phone: another phone's change arrives
    /// through a pull with the sync base written to match it (PullBatch), the next pull
    /// doesn't report it again (tokens saved), and after the owner stops sharing the
    /// record stays linked and still takes this phone's changes (no orphan).
    private func pullpath() async throws {
        await diagnose()
        let seed = TimerPayload(label: "Clash test", duration: 1800, alarmEnabled: false, vibrationEnabled: false)
        _ = await withCheckedContinuation { continuation in
            CloudSyncController.prepareShare(for: seed, access: .canChange, timeout: 60) { continuation.resume(returning: $0?.url) }
        }
        let link = try #require(CloudLinkStore.get(timerID: seed.id), "record created")
        defer { print("CLASH_PULLPATH id=\(seed.id)") }
        TimerStore.save(seed)
        func pull() async -> [TimerPayload] {
            await withCheckedContinuation { continuation in
                CloudSyncController.pullChanges { updated, _ in continuation.resume(returning: updated) }
            }
        }
        _ = await pull()  // the creation itself

        // 1. The other phone adds 5 min (fetch, change, save — never this phone's push).
        let before = try #require(await serverPayload(link), "server read")
        let remote = try #require(await record(link))
        remote["endDate"] = before.endDate.addingTimeInterval(300) as CKRecordValue
        remote["updatedAt"] = Date() as CKRecordValue
        remote["lastActorName"] = "Other phone" as CKRecordValue
        remote["lastAction"] = "extended" as CKRecordValue
        _ = try await Self.container.privateCloudDatabase.modifyRecords(saving: [remote], deleting: [], savePolicy: .ifServerRecordUnchanged)
        var arrived: TimerPayload?
        for _ in 0..<15 where arrived == nil {
            arrived = await pull().first { $0.id == seed.id }
            if arrived == nil { try await Task.sleep(for: .seconds(2)) }
        }
        let pulled = try #require(arrived, "the other phone's extend arrives through a pull")
        print("CLASH_PULLPATH 1 endOffset=\(Int(pulled.endDate.timeIntervalSince(before.endDate).rounded()))s")
        #expect(abs(pulled.endDate.timeIntervalSince(before.endDate) - 300) <= 1)
        let base = CloudSyncController.SyncBase.load(timerID: seed.id).flatMap(CloudSyncController.makePayload(from:))
        #expect(base.map { abs($0.endDate.timeIntervalSince(pulled.endDate)) <= 1 } == true, "base written with the pulled copy")
        TimerStore.save(pulled)  // as the app does, in the same turn
        let again = await pull()
        print("CLASH_PULLPATH 2 reportedAgain=\(again.contains { $0.id == seed.id })")
        #expect(!again.contains { $0.id == seed.id }, "tokens were saved: not reported twice")

        // 2. The owner stops sharing (Manage Sharing deletes the CKShare on the server).
        if let shareName = link.shareRecordName {
            let zone = CKRecordZone.ID(zoneName: link.zoneName, ownerName: link.zoneOwnerName)
            _ = try? await Self.container.privateCloudDatabase.modifyRecords(saving: [], deleting: [CKRecord.ID(recordName: shareName, zoneID: zone)])
        }
        CloudSyncController.didStopSharing(timerID: seed.id)
        let unshared = try #require(CloudLinkStore.get(timerID: seed.id), "still linked")
        #expect(!unshared.isShared)

        // 3. A pause afterwards still reaches the record.
        let paused = pulled.paused(at: Date())
        TimerStore.save(paused)
        await CloudSyncController.pushUpAwaiting(paused, action: "paused")
        let after = try #require(await serverPayload(link), "record still there")
        print("CLASH_PULLPATH 3 paused=\(after.isPaused)")
        #expect(after.isPaused, "the unshared record takes this phone's change")
        await purge()
    }

    /// One phone: the share sheet's "Who can change it" against real iCloud. A new timer
    /// is shared view only in one save; reading it back (no choice) keeps it view only;
    /// switching to "Can make changes" and back changes the permission, never the URL.
    private func viewonly() async throws {
        await diagnose()
        let payload = TimerPayload(label: "Clash test", duration: 1800, alarmEnabled: false, vibrationEnabled: false)
        TimerStore.save(payload)
        func prepare(_ access: CloudSyncController.ShareAccess?) async -> CloudSyncController.PreparedShare? {
            await withCheckedContinuation { continuation in
                CloudSyncController.prepareShare(for: payload, access: access, timeout: 60) { continuation.resume(returning: $0) }
            }
        }
        var marks: [Bool] = []
        let created = await prepare(.viewOnly); marks.append(CloudLinkStore.isShareViewOnly(timerID: payload.id))
        let reread = await prepare(nil); marks.append(CloudLinkStore.isShareViewOnly(timerID: payload.id))
        let opened = await prepare(.canChange); marks.append(CloudLinkStore.isShareViewOnly(timerID: payload.id))
        let closed = await prepare(.viewOnly); marks.append(CloudLinkStore.isShareViewOnly(timerID: payload.id))
        print("CLASH_VIEWONLY created=\(String(describing: created?.access)) reread=\(String(describing: reread?.access)) opened=\(String(describing: opened?.access)) closed=\(String(describing: closed?.access)) sameURL=\(Set([created?.url, reread?.url, opened?.url, closed?.url]).count == 1)")
        #expect(created?.access == .viewOnly)
        #expect(reread?.access == .viewOnly)
        #expect(opened?.access == .canChange)
        #expect(closed?.access == .viewOnly)
        #expect(created?.url != nil && Set([created?.url, reread?.url, opened?.url, closed?.url]).count == 1)
        // The mark the sheet falls back on when iCloud doesn't answer follows each change.
        #expect(marks == [true, true, false, true])
        // The server copy, not just what prepareShare reported.
        if let link = CloudLinkStore.get(timerID: payload.id), let record = await record(link), let shareID = record.share?.recordID,
           let share = try? await Self.container.privateCloudDatabase.record(for: shareID) as? CKShare {
            print("CLASH_VIEWONLY server publicPermission=\(share.publicPermission.rawValue)")
            #expect(share.publicPermission == .readOnly)
        } else {
            Issue.record("couldn't read the share back from the server")
        }
        await purge()
    }

    // MARK: per-person invites spike

    private func describe(_ participant: CKShare.Participant, in share: CKShare? = nil) -> String {
        let name = participant.userIdentity.nameComponents.map { PersonNameComponentsFormatter.localizedString(from: $0, style: .short) } ?? "-"
        let lookup = participant.userIdentity.lookupInfo.map { $0.emailAddress != nil ? "email" : $0.phoneNumber != nil ? "phone" : "id" } ?? "-"
        return "lookup=\(lookup) hasiCloud=\(participant.userIdentity.hasiCloudAccount) role=\(participant.role.rawValue) permission=\(participant.permission.rawValue) status=\(participant.acceptanceStatus.rawValue) approved=\(participant.isApprovedRequester) claimed=\(ShareInvites.isClaimed(participant)) oneTime=\(participant.role != .owner && (share?.oneTimeURL(for: participant.participantID) != nil)) name=\(name.isEmpty ? "-" : name) id=\(participant.participantID.suffix(6))"
    }

    private func inviteSetup() async throws {
        await diagnose()
        let payload = TimerPayload(label: "Clash test", duration: 3600, alarmEnabled: false, vibrationEnabled: false)
        TimerStore.save(payload)
        let zoneID = CKRecordZone.ID(zoneName: "SharedTimers", ownerName: CKCurrentUserDefaultName)
        let record = CKRecord(recordType: "Timer", recordID: CKRecord.ID(recordName: payload.id, zoneID: zoneID))
        CloudSyncController.applyFields(from: payload, to: record)
        let share = CKShare(rootRecord: record)
        share.publicPermission = .none
        share.allowsAccessRequests = true
        share[CKShare.SystemFieldKey.title] = payload.label as CKRecordValue
        let viewOnly = CKShare.Participant.oneTimeURLParticipant()
        viewOnly.permission = .readOnly
        let canChange = CKShare.Participant.oneTimeURLParticipant()
        canChange.permission = .readWrite
        share.addParticipant(viewOnly)
        share.addParticipant(canChange)
        let (saved, _) = try await Self.container.privateCloudDatabase.modifyRecords(saving: [record, share], deleting: [])
        let savedResult = try saved[share.recordID]?.get()
        let savedShare = try #require(savedResult as? CKShare)
        CloudLinkStore.set(CloudLink(timerID: payload.id, recordName: payload.id, zoneName: "SharedTimers", zoneOwnerName: CKCurrentUserDefaultName,
                                     isOwner: true, shareRecordName: savedShare.recordID.recordName))
        let roURL = savedShare.oneTimeURL(for: viewOnly.participantID)
        let rwURL = savedShare.oneTimeURL(for: canChange.participantID)
        for participant in savedShare.participants { print("CLASH_INVITE participant \(describe(participant))") }
        print("CLASH_INVITE id=\(payload.id) public=\(savedShare.publicPermission.rawValue) plain=\(savedShare.url?.absoluteString ?? "nil")")
        print("CLASH_INVITE ro=\(roURL?.absoluteString ?? "nil")")
        print("CLASH_INVITE rw=\(rwURL?.absoluteString ?? "nil")")
        print("CLASH_INVITE wrapped-ro=\(payload.url(liveShare: roURL).absoluteString)")
        #expect(roURL != nil && rwURL != nil && roURL != rwURL)
    }

    /// The app's own unwrapping (ContentView reads `ckshare` from a timer link).
    private func shareURL(from url: URL) -> URL {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "ckshare" }?.value
            .flatMap(URL.init(string:)) ?? url
    }

    private func writeAttempt(_ link: CloudLink) async -> String {
        guard let record = await record(link) else { return "no-record" }
        record["lastAction"] = "spike-\(Int(Date().timeIntervalSince1970))" as CKRecordValue
        do {
            let (saved, _) = try await Self.container.sharedCloudDatabase.modifyRecords(saving: [record], deleting: [], savePolicy: .changedKeys)
            switch saved[record.recordID] {
            case .success?: return "ok"
            case .failure(let error)?: return "failed code=\((error as? CKError)?.code.rawValue ?? -1) \(error.localizedDescription)"
            case nil: return "no-result"
            }
        } catch {
            return "threw code=\((error as? CKError)?.code.rawValue ?? -1) \(error.localizedDescription)"
        }
    }

    private func currentPermission(_ link: CloudLink) async -> String {
        guard let shareName = link.shareRecordName else { return "no-share-name" }
        let id = CKRecord.ID(recordName: shareName, zoneID: CKRecordZone.ID(zoneName: link.zoneName, ownerName: link.zoneOwnerName))
        do {
            let share = try await Self.container.sharedCloudDatabase.record(for: id) as? CKShare
            let me = share?.currentUserParticipant
            let others = share?.participants.map { describe($0) }.joined(separator: " | ") ?? "-"
            return "me.permission=\(me?.permission.rawValue ?? -1) me.role=\(me?.role.rawValue ?? -1) public=\(share?.publicPermission.rawValue ?? -1) participants=[\(others)]"
        } catch {
            return "share fetch failed code=\((error as? CKError)?.code.rawValue ?? -1) \(error.localizedDescription)"
        }
    }

    private func inviteJoin() async throws {
        await diagnose()
        let url = shareURL(from: try #require(env["CLASH_SHARE_URL"].flatMap(URL.init(string:))))
        // The metadata first, to see what this invite says before accepting it.
        do {
            let metadata = try await Self.container.shareMetadata(for: url)
            print("CLASH_JOIN metadata participantPermission=\(metadata.participantPermission.rawValue) role=\(metadata.participantRole.rawValue) status=\(metadata.participantStatus.rawValue) public=\(metadata.share.publicPermission.rawValue)")
        } catch {
            print("CLASH_JOIN metadata failed code=\((error as? CKError)?.code.rawValue ?? -1) \(error.localizedDescription)")
        }
        let accepted: TimerPayload? = await withCheckedContinuation { continuation in
            CloudSyncController.acceptShare(from: url) { continuation.resume(returning: $0) }
        }
        guard let accepted, let link = CloudLinkStore.get(timerID: accepted.id) else {
            print("CLASH_JOIN accept failed")
            return
        }
        print("CLASH_JOIN id=\(accepted.id) readOnlyFlag=\(TimerStore.isReadOnly(id: accepted.id))")
        print("CLASH_JOIN \(await currentPermission(link))")
        print("CLASH_JOIN write=\(await writeAttempt(link))")
    }

    private func invitePeek() async throws {
        await diagnose()
        let url = shareURL(from: try #require(env["CLASH_SHARE_URL"].flatMap(URL.init(string:))))
        do {
            let metadata = try await Self.container.shareMetadata(for: url)
            print("CLASH_PEEK metadata role=\(metadata.participantRole.rawValue) status=\(metadata.participantStatus.rawValue) permission=\(metadata.participantPermission.rawValue)")
        } catch {
            print("CLASH_PEEK metadata failed code=\((error as? CKError)?.code.rawValue ?? -1) \(error.localizedDescription)")
        }
    }

    private func ownerShare(_ id: String) async throws -> CKShare {
        let link = try #require(CloudLinkStore.get(timerID: id))
        let shareName = try #require(link.shareRecordName)
        let shareID = CKRecord.ID(recordName: shareName, zoneID: CKRecordZone.ID(zoneName: link.zoneName, ownerName: link.zoneOwnerName))
        return try #require(try await Self.container.privateCloudDatabase.record(for: shareID) as? CKShare)
    }

    private func inviteStatus() async throws {
        let share = try await ownerShare(env["CLASH_TIMER_ID"] ?? "")
        print("CLASH_STATUS public=\(share.publicPermission.rawValue) count=\(share.participants.count) url=\(share.url?.absoluteString ?? "nil")")
        for participant in share.participants { print("CLASH_STATUS \(describe(participant, in: share))") }
    }

    private func inviteFlip() async throws {
        let share = try await ownerShare(env["CLASH_TIMER_ID"] ?? "")
        let target: CKShare.ParticipantPermission = env["CLASH_PERMISSION"] == "rw" ? .readWrite : .readOnly
        var flipped = 0
        for participant in share.participants where participant.role != .owner && participant.acceptanceStatus == .accepted {
            participant.permission = target
            flipped += 1
        }
        do {
            let (saved, _) = try await Self.container.privateCloudDatabase.modifyRecords(saving: [share], deleting: [], savePolicy: .ifServerRecordUnchanged)
            let result = saved[share.recordID]
            if case .failure(let error)? = result { print("CLASH_FLIP save failed \(error)") }
            if case .success(let record)? = result, let savedShare = record as? CKShare {
                print("CLASH_FLIP flipped=\(flipped) to=\(target.rawValue)")
                for participant in savedShare.participants { print("CLASH_FLIP \(describe(participant))") }
            }
        } catch {
            print("CLASH_FLIP threw \(error)")
        }
    }

    private func inviteCheck() async throws {
        let link = try #require(CloudLinkStore.get(timerID: env["CLASH_TIMER_ID"] ?? ""))
        print("CLASH_CHECK \(await currentPermission(link))")
        print("CLASH_CHECK write=\(await writeAttempt(link))")
    }

    private func clashPayload() -> TimerPayload {
        let payload = TimerPayload(label: "Clash test", duration: 3600, alarmEnabled: false, vibrationEnabled: false)
        TimerStore.save(payload)
        return payload
    }

    private func outcome(_ outcome: ShareInvites.InviteOutcome) -> String {
        switch outcome {
        case .link(let url, let id): "link pid=\(id.prefix(6)) url=\(url.absoluteString)"
        case .everyoneShare: "everyoneShare"
        case .notOwner: "notOwner"
        case .failed: "failed"
        case .timerUnavailable: "timerUnavailable"
        case .timedOut(let id): "timedOut pid=\(id.prefix(6))"
        }
    }

    /// peer-list (participant): what this phone reads of the share's people, the
    /// question behind "Apple's screen or ours" (2026-12-20). Counts and states only,
    /// never names.
    private func peerList() async throws {
        let link = try #require(CloudLinkStore.get(timerID: env["CLASH_TIMER_ID"] ?? ""))
        let zone = CKRecordZone.ID(zoneName: link.zoneName, ownerName: link.zoneOwnerName)
        let shareID = try #require(link.shareRecordName.map { CKRecord.ID(recordName: $0, zoneID: zone) })
        let share = try #require(try await Self.container.sharedCloudDatabase.record(for: shareID) as? CKShare)
        print("CLASH_PEERS isOwner=\(link.isOwner) count=\(share.participants.count) me=\(share.currentUserParticipant.map { "\($0.role.rawValue)/\($0.acceptanceStatus.rawValue)" } ?? "nil")")
        for p in share.participants {
            print("CLASH_PEERS role=\(p.role.rawValue) status=\(p.acceptanceStatus.rawValue) perm=\(p.permission.rawValue) named=\(p.userIdentity.nameComponents != nil) me=\(p == share.currentUserParticipant)")
        }
    }

    private func nnInvite() async {
        await diagnose()
        let payload: TimerPayload
        if let id = env["CLASH_TIMER_ID"], let stored = TimerStore.loadAll().first(where: { $0.id == id }) {
            payload = stored
        } else {
            payload = TimerPayload(label: "Not Now test", duration: 3600, alarmEnabled: false, vibrationEnabled: false)
            TimerStore.save(payload)
        }
        let result = await ShareInvites.createInvite(for: payload, access: .viewOnly, label: "Pro", timeout: 30)
        print("CLASH_NN id=\(payload.id) \(outcome(result))")
        if case .link(let url, _) = result { print("CLASH_NN_URL=\(payload.url(liveShare: url).absoluteString)") }
        await layerLoad(payload.id)
    }

    private func layerLoad(_ id: String) async {
        guard let payload = TimerStore.loadAll().first(where: { $0.id == id }) else { return print("CLASH_LAYER load: no timer \(id)") }
        switch await ShareInvites.load(for: payload) {
        case nil: print("CLASH_LAYER load \(id.prefix(6)) nil")
        case .notShared?: print("CLASH_LAYER load \(id.prefix(6)) notShared")
        case .everyone(let access, let joined, _)?: print("CLASH_LAYER load \(id.prefix(6)) everyone access=\(String(describing: access)) joined=\(joined)")
        case .invites(let people)?:
            print("CLASH_LAYER load \(id.prefix(6)) invites count=\(people.count)")
            for person in people {
                print("CLASH_LAYER   \(person.status) label=\(person.label ?? "-") hasName=\(person.name != nil) access=\(String(describing: person.access)) req=\(person.isRequest)")
            }
        }
    }

    private func person(_ id: String) async -> (TimerPayload, ShareInvites.Person)? {
        guard let payload = TimerStore.loadAll().first(where: { $0.id == id }),
              case .invites(let people)? = await ShareInvites.load(for: payload),
              let found = people.first(where: { $0.label == env["CLASH_PERSON"] || $0.name == env["CLASH_PERSON"] }) else { return nil }
        return (payload, found)
    }

    private func layerSetup() async throws {
        await diagnose()
        // A: a timer not shared yet.
        let a = clashPayload()
        print("CLASH_LAYER A id=\(a.id)")
        let ro = await ShareInvites.createInvite(for: a, access: .viewOnly, label: "Grandma")
        print("CLASH_LAYER A ro \(outcome(ro))")
        let rw = await ShareInvites.createInvite(for: a, access: .canChange, label: "Sam")
        print("CLASH_LAYER A rw \(outcome(rw))")
        if case .link(let url, _) = ro { print("CLASH_LAYER A wrapped-ro=\(a.url(liveShare: url).absoluteString)") }
        if case .link(let url, _) = rw { print("CLASH_LAYER A wrapped-rw=\(a.url(liveShare: url).absoluteString)") }
        let slow = await ShareInvites.createInvite(for: a, access: .viewOnly, label: "Slow", timeout: 0.01)
        print("CLASH_LAYER A slow \(outcome(slow))")
        if case .timedOut(let pid) = slow {
            var landed: URL?
            for _ in 0..<15 where landed == nil {
                try? await Task.sleep(for: .seconds(1))
                landed = await ShareInvites.inviteURL(for: a, participantID: pid)
            }
            print("CLASH_LAYER A slow retry landed=\(landed != nil)")
        }
        await layerLoad(a.id)
        // B: an owner link whose record is gone from iCloud.
        let b = clashPayload()
        CloudLinkStore.set(CloudLink(timerID: b.id, recordName: b.id, zoneName: "SharedTimers", zoneOwnerName: CKCurrentUserDefaultName,
                                     isOwner: true, shareRecordName: nil))
        print("CLASH_LAYER B missing-record \(outcome(await ShareInvites.createInvite(for: b, access: .viewOnly, label: "B")))")
        // C: an "everyone on the link" share from before invites, switched.
        let c = clashPayload()
        let prepared: CloudSyncController.PreparedShare? = await withCheckedContinuation { continuation in
            CloudSyncController.prepareShare(for: c, access: .canChange) { continuation.resume(returning: $0) }
        }
        print("CLASH_LAYER C everyone prepared=\(prepared != nil)")
        print("CLASH_LAYER C invite-before-switch \(outcome(await ShareInvites.createInvite(for: c, access: .viewOnly, label: "C")))")
        await layerLoad(c.id)
        print("CLASH_LAYER C switch=\(await ShareInvites.switchToInvites(c))")
        await layerLoad(c.id)
        print("CLASH_LAYER C invite-after-switch \(outcome(await ShareInvites.createInvite(for: c, access: .viewOnly, label: "C")))")
        let again: CloudSyncController.PreparedShare? = await withCheckedContinuation { continuation in
            CloudSyncController.prepareShare(for: c, access: .canChange) { continuation.resume(returning: $0) }
        }
        print("CLASH_LAYER C prepareShare-on-invites=\(again == nil ? "refused" : "CHANGED IT")")
        await layerLoad(c.id)
    }

    /// The app's own pull (its ownerShareChanged hook is installed by AppDelegate in the
    /// test host), then what it left: a leaver's invite cancelled, requests announced.
    private func layerPull() async {
        let id = env["CLASH_TIMER_ID"] ?? ""
        let hooked = CloudSyncController.ownerShareChanged != nil
        await withCheckedContinuation { continuation in
            CloudSyncController.pullChanges(peek: false) { _, _ in continuation.resume() }
        }
        try? await Task.sleep(for: .seconds(6))
        let memory = ShareInvites.MemoryStore.get(id)
        print("CLASH_LAYER pull hooked=\(hooked) announced=\(memory.announced.count) removed=\(memory.removed.count) joined=\(memory.joined.count)")
        let pending = await UNUserNotificationCenter.current().deliveredNotifications()
            .filter { $0.request.content.categoryIdentifier == NotificationScheduler.accessRequestCategoryID }
        print("CLASH_LAYER pull request-alerts=\(pending.count) body=\(pending.first.map { $0.request.content.body.isEmpty ? "-" : "set" } ?? "-")")
        await layerLoad(id)
    }

    /// Request alerts already in Notification Center, read first thing (before this
    /// launch's own pull could post one): "app" = posted by the app after a pull
    /// (identifier access-request-…), "service" = CloudKit's alert rewritten by the
    /// notification service.
    private func layerDelivered() async {
        let delivered = await UNUserNotificationCenter.current().deliveredNotifications()
        let requests = delivered.filter { $0.request.content.categoryIdentifier == NotificationScheduler.accessRequestCategoryID }
        print("CLASH_LAYER delivered all=\(delivered.count) requests=\(requests.count)")
        for item in requests {
            let by = item.request.identifier.hasPrefix("access-request-") ? "app" : "service"
            print("CLASH_LAYER   by=\(by) at=\(Int(Date().timeIntervalSince(item.date)))s-ago timer=\(((item.request.content.userInfo["timerID"] as? String) ?? "-").prefix(8)) hasRequester=\((item.request.content.userInfo["requesterID"] as? String)?.isEmpty == false)")
        }
    }

    /// A new per-person timer with two invites ("Used", "Unused"), for the missed-leave
    /// and closed-app checks: prints its id, plain share URL and the "Used" invite link.
    private func layerFresh() async throws {
        await diagnose()
        let payload = clashPayload()
        let used = await ShareInvites.createInvite(for: payload, access: .canChange, label: "Used", timeout: 30)
        let unused = await ShareInvites.createInvite(for: payload, access: .viewOnly, label: "Unused", timeout: 30)
        let share = try await ownerShare(payload.id)
        print("CLASH_FRESH id=\(payload.id) plain=\(share.url?.absoluteString ?? "nil")")
        if case .link(let url, _) = used { print("CLASH_FRESH used=\(payload.url(liveShare: url).absoluteString)") }
        print("CLASH_FRESH unused=\(outcome(unused).prefix(20))")
    }

    /// What the app does on open: read this person's shares directly and announce
    /// requests not announced yet; then list the request alerts now delivered.
    private func layerCheck() async {
        await diagnose()
        await layerDelivered()
        await ShareInvites.checkForRequests()
        try? await Task.sleep(for: .seconds(2))
        print("CLASH_LAYER after check:")
        await layerDelivered()
    }

    /// acceptShare as the app calls it: joins, or says the owner must be asked.
    private func layerAccept() async {
        await diagnose()
        guard let raw = env["CLASH_SHARE_URL"].flatMap(URL.init(string:)) else { return print("CLASH_LAYER accept no url") }
        var asked: CloudSyncController.AccessRequestNeeded?
        let payload: TimerPayload? = await withCheckedContinuation { continuation in
            CloudSyncController.acceptShare(from: shareURL(from: raw), needsRequest: { asked = $0 }) { continuation.resume(returning: $0) }
        }
        print("CLASH_LAYER accept-meta public=\((try? await Self.container.shareMetadata(for: shareURL(from: raw)))?.share.publicPermission.rawValue ?? -1) role=\((try? await Self.container.shareMetadata(for: shareURL(from: raw)))?.participantRole.rawValue ?? -1)")
        print("CLASH_LAYER accept joined=\(payload != nil) needsRequest=\(asked != nil) owner=\(asked?.ownerName != nil) label=\(asked?.label ?? "-") idMatches=\(asked.map { $0.timerID == env["CLASH_TIMER_ID"] } ?? false)")
        if asked != nil, env["CLASH_ASK"] == "1", let asked {
            print("CLASH_LAYER ask sent=\(await ShareInvites.requestAccess(asked.shareURL))")
        }
    }

    private func layerAccess() async {
        guard let (payload, found) = await person(env["CLASH_TIMER_ID"] ?? "") else { return print("CLASH_LAYER access: no person") }
        let ok = await ShareInvites.setAccess(env["CLASH_PERMISSION"] == "rw" ? .canChange : .viewOnly, for: found.id, in: payload)
        print("CLASH_LAYER access ok=\(ok)")
        await layerLoad(payload.id)
    }

    private func layerRemove() async {
        guard let (payload, found) = await person(env["CLASH_TIMER_ID"] ?? "") else { return print("CLASH_LAYER remove: no person") }
        print("CLASH_LAYER remove ok=\(await ShareInvites.remove(found.id, from: payload))")
        await layerLoad(payload.id)
    }

    private func layerDecide() async {
        guard let payload = TimerStore.loadAll().first(where: { $0.id == env["CLASH_TIMER_ID"] }),
              case .invites(let people)? = await ShareInvites.load(for: payload),
              let asking = people.first(where: \.isRequest), let rid = asking.requesterID else { return print("CLASH_LAYER decide: nobody asking") }
        let ok = env["CLASH_DECIDE"] == "deny" ? await ShareInvites.deny(rid, in: payload) : await ShareInvites.approve(rid, access: .viewOnly, in: payload)
        print("CLASH_LAYER decide \(env["CLASH_DECIDE"] ?? "-") ok=\(ok)")
        await layerLoad(payload.id)
    }

    private func saveShare(_ share: CKShare, tag: String) async {
        do {
            let (saved, _) = try await Self.container.privateCloudDatabase.modifyRecords(saving: [share], deleting: [], savePolicy: .ifServerRecordUnchanged)
            switch saved[share.recordID] {
            case .success(let record)?:
                let savedShare = record as? CKShare
                print("\(tag) saved requests=\(savedShare?.allowsAccessRequests ?? false) requesters=\(savedShare?.requesters.count ?? -1)")
                for participant in savedShare?.participants ?? [] { print("\(tag) \(describe(participant, in: savedShare))") }
            case .failure(let error)?: print("\(tag) save failed code=\((error as? CKError)?.code.rawValue ?? -1) \(error)")
            case nil: print("\(tag) no result")
            }
        } catch {
            print("\(tag) threw \(error)")
        }
    }

    private func inviteRevoke(accepted: Bool) async throws {
        let share = try await ownerShare(env["CLASH_TIMER_ID"] ?? "")
        var removed = 0
        for participant in share.participants where participant.role != .owner && (participant.acceptanceStatus == .accepted) == accepted {
            share.removeParticipant(participant)
            removed += 1
        }
        print("CLASH_REVOKE accepted=\(accepted) removed=\(removed)")
        await saveShare(share, tag: "CLASH_REVOKE")
    }

    private func inviteRequest() async {
        await diagnose()
        guard let raw = env["CLASH_SHARE_URL"].flatMap(URL.init(string:)) else { return print("CLASH_REQUEST no url") }
        let url = shareURL(from: raw)
        do {
            let metadata = try await Self.container.shareMetadata(for: url)
            print("CLASH_REQUEST metadata participantPermission=\(metadata.participantPermission.rawValue) role=\(metadata.participantRole.rawValue) status=\(metadata.participantStatus.rawValue)")
        } catch {
            print("CLASH_REQUEST metadata failed code=\((error as? CKError)?.code.rawValue ?? -1) \(error.localizedDescription)")
        }
        let result: String = await withCheckedContinuation { continuation in
            let operation = CKShareRequestAccessOperation(shareURLs: [url])
            var perURL = "none"
            operation.perShareAccessRequestResultBlock = { _, result in
                if case .failure(let error) = result { perURL = "failed code=\((error as? CKError)?.code.rawValue ?? -1) \(error.localizedDescription)" } else { perURL = "ok" }
            }
            operation.shareAccessRequestResultBlock = { result in
                if case .failure(let error) = result { continuation.resume(returning: "\(perURL) overall-failed code=\((error as? CKError)?.code.rawValue ?? -1)") } else { continuation.resume(returning: perURL) }
            }
            Self.container.add(operation)
        }
        print("CLASH_REQUEST result=\(result)")
    }

    private func inviteRequests() async throws {
        let share = try await ownerShare(env["CLASH_TIMER_ID"] ?? "")
        print("CLASH_REQUESTS allows=\(share.allowsAccessRequests) count=\(share.requesters.count) blocked=\(share.blockedIdentities.count)")
        for requester in share.requesters {
            let name = requester.userIdentity.nameComponents.map { PersonNameComponentsFormatter.localizedString(from: $0, style: .short) } ?? ""
            let lookup = requester.participantLookupInfo.emailAddress != nil ? "email" : requester.participantLookupInfo.phoneNumber != nil ? "phone" : "id"
            print("CLASH_REQUESTS requester name=\(name.isEmpty ? "-" : name) lookup=\(lookup)")
        }
        guard let first = share.requesters.first else { return }
        switch env["CLASH_DECIDE"] {
        case "approve-ro":
            let participant: CKShare.Participant? = await withCheckedContinuation { continuation in
                let operation = CKFetchShareParticipantsOperation(userIdentityLookupInfos: [first.participantLookupInfo])
                var found: CKShare.Participant?
                operation.perShareParticipantResultBlock = { _, result in if case .success(let p) = result { found = p } }
                operation.fetchShareParticipantsResultBlock = { _ in continuation.resume(returning: found) }
                Self.container.add(operation)
            }
            guard let participant else { return print("CLASH_REQUESTS participant lookup failed") }
            participant.permission = .readOnly
            share.addParticipant(participant)
            await saveShare(share, tag: "CLASH_APPROVE")
        case "deny":
            share.denyRequesters([first])
            await saveShare(share, tag: "CLASH_DENY")
        default: break
        }
    }

    /// Whether a change to the share (a request, a join, a leave) shows up in the owner's
    /// zone changes — what the app's subscription + pull would see.
    private func inviteChanges(mark: Bool) async {
        let zoneID = CKRecordZone.ID(zoneName: "SharedTimers", ownerName: CKCurrentUserDefaultName)
        let key = "clashInviteZoneToken"
        let previous = UserDefaults.standard.data(forKey: key).flatMap { try? NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: $0) }
        let (changed, token): ([String], CKServerChangeToken?) = await withCheckedContinuation { continuation in
            let configuration = CKFetchRecordZoneChangesOperation.ZoneConfiguration(previousServerChangeToken: mark ? nil : previous)
            let operation = CKFetchRecordZoneChangesOperation(recordZoneIDs: [zoneID], configurationsByRecordZoneID: [zoneID: configuration])
            var names: [String] = []
            var latest: CKServerChangeToken?
            operation.recordWasChangedBlock = { _, result in
                if case .success(let record) = result {
                    if let share = record as? CKShare {
                        names.append("share(requesters=\(share.requesters.count) participants=\(share.participants.count))")
                    } else {
                        names.append(record.recordType)
                    }
                }
            }
            operation.recordZoneFetchResultBlock = { _, result in if case .success(let value) = result { latest = value.serverChangeToken } }
            operation.fetchRecordZoneChangesResultBlock = { _ in continuation.resume(returning: (names, latest)) }
            operation.qualityOfService = .userInitiated
            Self.container.privateCloudDatabase.add(operation)
        }
        if let token, let data = try? NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: true) {
            UserDefaults.standard.set(data, forKey: key)
        }
        print(mark ? "CLASH_MARK saved=\(token != nil) all=\(changed.count)" : "CLASH_CHANGES since-mark=\(changed.joined(separator: ", "))")
    }

    private func inviteLeave() async throws {
        let id = try #require(env["CLASH_TIMER_ID"])
        let link = try #require(CloudLinkStore.get(timerID: id))
        let shareName = try #require(link.shareRecordName)
        let shareID = CKRecord.ID(recordName: shareName, zoneID: CKRecordZone.ID(zoneName: link.zoneName, ownerName: link.zoneOwnerName))
        do {
            _ = try await Self.container.sharedCloudDatabase.modifyRecords(saving: [], deleting: [shareID])
            print("CLASH_LEAVE ok")
        } catch {
            print("CLASH_LEAVE failed \(error)")
        }
        CloudLinkStore.remove(timerID: id)
        TimerStore.delete(id: id)
    }

    /// Read-only: does every stored CloudLink still find its record in this environment?
    private func linksCheck() async {
        let links = CloudLinkStore.all().values
        var found = 0, missing = 0, failed = 0, shared = 0
        for link in links {
            let zone = CKRecordZone.ID(zoneName: link.zoneName, ownerName: link.zoneOwnerName)
            let database = link.isOwner ? Self.container.privateCloudDatabase : Self.container.sharedCloudDatabase
            do {
                let record = try await database.record(for: CKRecord.ID(recordName: link.recordName, zoneID: zone))
                found += 1
                if record.share != nil { shared += 1 }
                print("CLASH_LINK found owner=\(link.isOwner) stored=\(TimerStore.loadAll().contains { $0.id == link.timerID }) test=\(record["label"] as? String == "Clash test") share=\(record.share != nil)")
            } catch let error as CKError where error.code == .unknownItem || error.code == .zoneNotFound {
                missing += 1
                print("CLASH_LINK missing owner=\(link.isOwner) stored=\(TimerStore.loadAll().contains { $0.id == link.timerID }) code=\(error.code.rawValue) hasShare=\(link.shareRecordName != nil)")
            } catch {
                failed += 1
            }
        }
        let stored = TimerStore.loadAll()
        print("CLASH_LINKS total=\(links.count) owner=\(links.filter(\.isOwner).count) found=\(found) withShare=\(shared) missing=\(missing) failed=\(failed) stored=\(stored.count) storedWithLink=\(stored.filter { CloudLinkStore.get(timerID: $0.id) != nil }.count)")
    }

    private func purge() async {
        var removed = 0
        for link in CloudLinkStore.all().values where link.isOwner {
            guard let record = await record(link), record["label"] as? String == "Clash test" else { continue }
            _ = try? await Self.container.privateCloudDatabase.modifyRecords(saving: [], deleting: [record.recordID])
            CloudLinkStore.remove(timerID: link.timerID)
            CloudSyncController.SyncBase.remove(timerID: link.timerID)
            removed += 1
        }
        for payload in TimerStore.loadAll() where payload.label == "Clash test" { TimerStore.delete(id: payload.id) }
        // A queued owner delete whose record still exists here as a test record: finish it.
        // Anything else in the queue is left alone (it may be one of the person's own).
        var finished = 0
        for link in CloudLinkStore.pendingDeletes() {
            guard let record = await record(link), record["label"] as? String == "Clash test" else { continue }
            _ = try? await Self.container.privateCloudDatabase.modifyRecords(saving: [], deleting: [record.recordID])
            CloudLinkStore.removePendingDelete(timerID: link.timerID)
            finished += 1
        }
        let left = TimerStore.loadAll().filter { $0.label == "Clash test" }.count
        print("CLASH_PURGE removed=\(removed) queuedFinished=\(finished) queued=\(CloudLinkStore.pendingDeletes().count) storedLeft=\(left)")
    }

    private func cleanup() async {
        guard let id = env["CLASH_TIMER_ID"] else { return }
        CloudSyncController.pushDelete(id: id)
        TimerStore.delete(id: id)
        // An aborted `NN_ANSWER=kill` run leaves its offer remembered: it would pop up
        // over later device UI tests.
        UnansweredOffers.remove(id)
        try? await Task.sleep(for: .seconds(5))
        print("CLASH_CLEANUP id=\(id) linkLeft=\(CloudLinkStore.get(timerID: id) != nil)")
    }

    // MARK: helpers

    /// Account and zone state, so a failed run says why.
    private func diagnose() async {
        let status = try? await Self.container.accountStatus()
        // The opaque per-container user id (no name or address): compares two phones' accounts.
        let user = try? await Self.container.userRecordID()
        print("CLASH_ACCOUNT status=\(status.map { String(describing: $0.rawValue) } ?? "error") user=\(user?.recordName.suffix(8) ?? "nil")")
        do {
            // Per-zone failures come back in the results, not as a throw.
            let (saved, _) = try await Self.container.privateCloudDatabase.modifyRecordZones(saving: [CKRecordZone(zoneName: "SharedTimers")], deleting: [])
            for (_, result) in saved {
                switch result {
                case .success: print("CLASH_ZONE ok")
                case .failure(let error): print("CLASH_ZONE error=\(error)")
                }
            }
        } catch {
            print("CLASH_ZONE error=\(error)")
        }
    }

    // MARK: - Audit 2026-12-17 (sync F4, invites H1)
    //
    // F4, three steps, no timing needed:
    //   base-join   (participant) CLASH_SHARE_URL: accepts through the app layer and stores
    //               the accepted copy, as the app does; prints whether a sync base exists
    //   base-change (owner)       CLASH_TIMER_ID: turns Vibrate on in the record (raw save)
    //   base-extend (participant) CLASH_TIMER_ID: +5 min from its stored copy (it never pulled
    //               the owner's change), pushed by the app's pushUp; the owner's Vibrate must
    //               survive and the end move 5 min
    // invite-deleted (owner): a timer deleted here gets no invite and no record

    /// owner-pause (owner): CLASH_TIMER_ID paused through the app's own push.
    private func ownerPause() async throws {
        let id = try #require(env["CLASH_TIMER_ID"])
        let link = try #require(CloudLinkStore.get(timerID: id))
        let server = try #require(await serverPayload(link))
        // Pause only (device runs execute each test twice; a toggle resumed it again).
        let paused = server.isPaused ? server : server.paused()
        TimerStore.save(paused)
        if !server.isPaused { await CloudSyncController.pushUpAwaiting(paused, action: "paused") }
        let after = try #require(await serverPayload(link))
        print("CLASH_OWNER_PAUSE paused=\(after.isPaused) upd=\(after.updatedAt?.timeIntervalSince1970 ?? 0)")
        #expect(after.isPaused == paused.isPaused)
    }

    /// follow (participant, after owner-pause): the app's own pull brings the owner's
    /// change in. Pins `ignoresSharedZoneChange` against the owner name CloudKit really
    /// gives a joined zone (re-audit; the spelling was never seen on two phones).
    private func follow() async throws {
        let id = try #require(env["CLASH_TIMER_ID"])
        let link = try #require(CloudLinkStore.get(timerID: id))
        let server = try #require(await serverPayload(link))
        let before = TimerStore.loadAll().first { $0.id == id }
        let (updated, deleted): ([TimerPayload], [String]) = await withCheckedContinuation { continuation in
            CloudSyncController.pullChanges { updated, deleted in continuation.resume(returning: (updated, deleted)) }
        }
        // Handled as the app's own pull handles them (this host shares the installed
        // app's store, tokens and bases): every copy saved, every deletion applied, or
        // the committed tokens would skip them for the app. Arming waits for its launch.
        TimerStore.save(contentsOf: updated)
        for gone in deleted { TimerStore.delete(id: gone) }
        let stored = TimerStore.loadAll().first { $0.id == id }
        // The real test: the owner's pause arrives through the shared-zone filter.
        print("CLASH_FOLLOW inPull=\(updated.contains { $0.id == id }) beforePaused=\(before.map { "\($0.isPaused)" } ?? "missing") serverPaused=\(server.isPaused) storedPaused=\(stored.map { "\($0.isPaused)" } ?? "missing") pulled=\(updated.count) deleted=\(deleted.count) owner=\(link.zoneOwnerName.hasPrefix("_") ? "record-name" : link.zoneOwnerName)")
        // The installed app may have pulled it first (a push woke it): then `inPull` is
        // false and the stored copy alone shows the filter let it through.
        #expect(stored?.isPaused == server.isPaused)
    }

    private func baseJoin() async throws {
        await diagnose()
        let url = try #require(env["CLASH_SHARE_URL"].flatMap(URL.init(string:)))
        let accepted: TimerPayload? = await withCheckedContinuation { continuation in
            CloudSyncController.acceptShare(from: url) { continuation.resume(returning: $0) }
        }
        let payload = try #require(accepted)
        TimerStore.save(payload)
        print("CLASH_BASE_JOIN id=\(payload.id) base=\(CloudSyncController.SyncBase.load(timerID: payload.id) != nil) vib=\(payload.vibrationEnabled)")
        #expect(CloudLinkStore.get(timerID: payload.id)?.isOwner == false)
    }

    private func baseChange() async throws {
        let id = try #require(env["CLASH_TIMER_ID"])
        let link = try #require(CloudLinkStore.get(timerID: id))
        if let t0 = env["CLASH_T0"].flatMap(Double.init) { await sleep(until: Date(timeIntervalSince1970: t0)) }
        let record = try #require(await record(link))
        record["vibrationEnabled"] = true as CKRecordValue
        record["updatedAt"] = Date() as CKRecordValue
        let (saved, _) = try await Self.container.privateCloudDatabase.modifyRecords(saving: [record], deleting: [], savePolicy: .changedKeys)
        var ok = false
        if case .success? = saved[record.recordID] { ok = true }
        print("CLASH_BASE_CHANGE saved=\(ok) at=\(String(format: "%.1f", Date().timeIntervalSince1970))")
        #expect(ok)
    }

    private func baseExtend() async throws {
        // Timed: 2 s after the owner's change, before its push reaches this phone.
        if let t0 = env["CLASH_T0"].flatMap(Double.init) { await sleep(until: Date(timeIntervalSince1970: t0 + 2)) }
        let id = try #require(env["CLASH_TIMER_ID"] ?? TimerStore.loadAll().last(where: { $0.label == "Clash test" })?.id)
        let stored = try #require(TimerStore.loadAll().first(where: { $0.id == id }))
        let link = try #require(CloudLinkStore.get(timerID: id))
        let base = CloudSyncController.SyncBase.load(timerID: id)
        print("CLASH_BASE_BEFORE at=\(String(format: "%.1f", Date().timeIntervalSince1970)) base=\(base != nil) baseVib=\(base.flatMap(CloudSyncController.makePayload(from:)).map { "\($0.vibrationEnabled)" } ?? "-")")
        let extended = stored.extended(by: 300)
        TimerStore.save(extended)
        await CloudSyncController.pushUpAwaiting(extended, action: "extended")
        let server = try #require(await serverPayload(link))
        let moved = server.endDate.timeIntervalSince(stored.endDate)
        print("CLASH_BASE_EXTEND storedVib=\(stored.vibrationEnabled) serverVib=\(server.vibrationEnabled) endMoved=\(String(format: "%.1f", moved))")
        #expect(server.vibrationEnabled, "the owner's Vibrate was undone by the participant's extend")
        #expect(abs(moved - 300) < 2)
    }

    /// F7 (one phone): a record deleted on the server while this phone's tokens are
    /// reset (expired, account change, Sync turned on) must still be removed here.
    private func refetchGone() async throws {
        await diagnose()
        let payload = TimerPayload(label: "Clash test", duration: 1800, alarmEnabled: false, vibrationEnabled: false)
        let zoneID = CKRecordZone.ID(zoneName: CloudSyncController.zoneName, ownerName: CKCurrentUserDefaultName)
        let recordID = CKRecord.ID(recordName: payload.id, zoneID: zoneID)
        let record = CKRecord(recordType: "Timer", recordID: recordID)
        CloudSyncController.applyFields(from: payload, to: record)
        _ = try await Self.container.privateCloudDatabase.modifyRecords(saving: [record], deleting: [])
        CloudLinkStore.set(CloudLink(timerID: payload.id, recordName: payload.id, zoneName: zoneID.zoneName,
                                     zoneOwnerName: zoneID.ownerName, isOwner: true, shareRecordName: nil))
        TimerStore.save(payload)
        _ = try await Self.container.privateCloudDatabase.modifyRecords(saving: [], deleting: [recordID])
        CloudSyncController.refetchOwnRecords()
        let deleted: [String] = await withCheckedContinuation { continuation in
            CloudSyncController.pullChanges { _, deleted in continuation.resume(returning: deleted) }
        }
        print("CLASH_REFETCH_GONE reported=\(deleted.contains(payload.id)) deletedCount=\(deleted.count)")
        #expect(deleted.contains(payload.id), "a timer deleted on the server stayed after a refetch from scratch")
        TimerStore.delete(id: payload.id)
        CloudLinkStore.remove(timerID: payload.id)
    }

    /// F3 (participant): Remove from My Timers through the app layer (`pushDelete`, as
    /// at the end of Undo). Then `layer-load` on the owner should show "Removed it".
    private func layerLeave() async {
        guard let id = env["CLASH_TIMER_ID"] else { Issue.record("CLASH_TIMER_ID"); return }
        #expect(CloudLinkStore.get(timerID: id)?.isOwner == false)
        TimerStore.delete(id: id)
        CloudSyncController.pushDelete(id: id)
        for _ in 0..<150 where CloudLinkStore.pendingLeaves().contains(where: { $0.timerID == id }) {
            try? await Task.sleep(for: .milliseconds(100))
        }
        let left = !CloudLinkStore.pendingLeaves().contains { $0.timerID == id }
        print("CLASH_LAYER_LEAVE settled=\(left)")
        #expect(left)
    }

    /// Read-only: for CLASH_IDS (comma-separated), the link, the stored copy and whether
    /// the record exists on the server (looked up by the timer id in the private zone too).
    /// Reads an invite's share metadata only (no accept, no UI): does that alone claim a
    /// one-time slot? Compare the owner's `invite-status` before and after.
    /// `CLASH_SHARE_URL` is the iCloud share URL (the `ckshare` value).
    private func metadataOnly() async {
        guard let text = env["CLASH_SHARE_URL"], let url = URL(string: text) else {
            return print("CLASH_META no CLASH_SHARE_URL")
        }
        let membership = await withCheckedContinuation { done in
            CloudSyncController.shareMembership(from: url) { done.resume(returning: $0) }
        }
        print("CLASH_META membership=\(membership)")
    }

    private func linkOf() async {
        for id in (env["CLASH_IDS"] ?? "").split(separator: ",").map(String.init) {
            let link = CloudLinkStore.get(timerID: id)
            let onServer: String
            let zone = CKRecordZone.ID(zoneName: link?.zoneName ?? CloudSyncController.zoneName, ownerName: link?.zoneOwnerName ?? CKCurrentUserDefaultName)
            let database = link?.isOwner == false ? Self.container.sharedCloudDatabase : Self.container.privateCloudDatabase
            do {
                let record = try await database.record(for: CKRecord.ID(recordName: link?.recordName ?? id, zoneID: zone))
                onServer = "yes share=\(record.share != nil)"
            } catch { onServer = "no \((error as? CKError)?.code.rawValue ?? -1)" }
            print("CLASH_LINK_OF \(id.prefix(8)) link=\(link.map { "owner=\($0.isOwner) zoneOwner=\($0.zoneOwnerName) share=\($0.shareRecordName != nil)" } ?? "none") stored=\(TimerStore.loadAll().contains { $0.id == id }) left=\(CloudLinkStore.hasLeft(timerID: id)) offer=\(UnansweredOffers.get(id).map { "joined=\($0.joined),wasMember=\($0.wasMember.map(String.init) ?? "nil"),declined=\($0.declined),hidden=\($0.hidden)" } ?? "none") retry=\(CloudLinkStore.acceptRetries()[id] != nil) server=\(onServer)")
            for line in OfferTrace.lines(for: id) { print("CLASH_TRACE \(line)") }
        }
    }

    /// S2 (one phone): a pause whose push failed is owed; a pull meanwhile leaves the
    /// paused copy alone, and the re-send keeps another phone's Vibrate change.
    /// S1 on real iCloud: a push reserved at save (arming still running) keeps a pull
    /// off the timer; when it's sent, both its pause and another phone's Vibrate stand.
    private func s1Gap() async throws {
        await diagnose()
        let payload = TimerPayload(label: "S1 test", duration: 1800, alarmEnabled: false, vibrationEnabled: false)
        let zoneID = CKRecordZone.ID(zoneName: CloudSyncController.zoneName, ownerName: CKCurrentUserDefaultName)
        let recordID = CKRecord.ID(recordName: payload.id, zoneID: zoneID)
        let fresh = CKRecord(recordType: "Timer", recordID: recordID)
        CloudSyncController.applyFields(from: payload, to: fresh)
        let (saved, _) = try await Self.container.privateCloudDatabase.modifyRecords(saving: [fresh], deleting: [])
        let base = try #require(try saved[recordID]?.get())
        CloudLinkStore.set(CloudLink(timerID: payload.id, recordName: payload.id, zoneName: zoneID.zoneName,
                                     zoneOwnerName: zoneID.ownerName, isOwner: true, shareRecordName: nil))
        CloudSyncController.SyncBase.store(base, timerID: payload.id)
        TimerStore.save(payload)
        try await Task.sleep(for: .seconds(1))
        // Paused here: saved, push reserved, arming not done yet.
        let paused = payload.paused()
        TimerStore.save(paused)
        let reserved = CloudSyncController.reservePush(paused, action: "paused")
        // The other phone turns Vibrate on meanwhile, and a pull lands in the gap.
        let server = try await Self.container.privateCloudDatabase.record(for: recordID)
        server["vibrationEnabled"] = true as CKRecordValue
        server["updatedAt"] = Date() as CKRecordValue
        _ = try await Self.container.privateCloudDatabase.modifyRecords(saving: [server], deleting: [], savePolicy: .changedKeys)
        let pulled: [TimerPayload] = await withCheckedContinuation { continuation in
            CloudSyncController.pullChanges { updated, _ in continuation.resume(returning: updated) }
        }
        TimerStore.save(contentsOf: pulled)
        let storedPaused = TimerStore.loadAll().first { $0.id == payload.id }?.isPaused == true
        await reserved.send()
        let after = try #require(CloudSyncController.makePayload(from: try await Self.container.privateCloudDatabase.record(for: recordID)))
        print("CLASH_S1 pullSkipped=\(!pulled.contains { $0.id == payload.id }) storedPaused=\(storedPaused) serverPaused=\(after.isPaused) serverVib=\(after.vibrationEnabled)")
        #expect(!pulled.contains { $0.id == payload.id }, "the pull stored over the reserved push")
        #expect(after.isPaused)
        #expect(after.vibrationEnabled, "the reserved push undid the other phone's Vibrate")
        _ = try? await Self.container.privateCloudDatabase.modifyRecords(saving: [], deleting: [recordID])
        TimerStore.delete(id: payload.id)
        CloudLinkStore.remove(timerID: payload.id)
    }

    /// Sync F8, step 1: make the stored registration a week and a day old, so the real
    /// app's next launch saves the subscriptions again (the host never registers).
    private func subsAge() {
        let defaults = UserDefaults(suiteName: "group.com.lokesh.sharedTimer")
        let before = defaults?.object(forKey: "cloudSubscriptionsRegistered.v3")
        defaults?.set(Date().timeIntervalSince1970 - 8 * 86_400, forKey: "cloudSubscriptionsRegistered.v3")
        print("CLASH_SUBS aged before=\(String(describing: before))")
    }

    /// Sync F8, step 2 (after launching the real app): the stamp is fresh and both
    /// database subscriptions exist in iCloud with the alert text.
    private func subsCheck() async throws {
        let stamp = UserDefaults(suiteName: "group.com.lokesh.sharedTimer")?.double(forKey: "cloudSubscriptionsRegistered.v3") ?? 0
        let age = Date().timeIntervalSince1970 - stamp
        let privateSubs = try await Self.container.privateCloudDatabase.allSubscriptions()
        let sharedSubs = try await Self.container.sharedCloudDatabase.allSubscriptions()
        let ids = (privateSubs + sharedSubs).map { "\($0.subscriptionID):\($0.notificationInfo?.alertLocalizationKey ?? "nil")" }
        print("CLASH_SUBS stampAge=\(Int(age))s subs=\(ids)")
        #expect(age < 3600, "the app didn't re-register")
        #expect(privateSubs.count >= 1 && sharedSubs.count >= 1)
    }

    /// Pull gate on real iCloud: three pulls started at once all complete, the gate is
    /// free afterwards, and the stored copy matches the server's change.
    private func pullGate() async throws {
        await diagnose()
        let payload = TimerPayload(label: "Gate test", duration: 1800, alarmEnabled: false, vibrationEnabled: false)
        let zoneID = CKRecordZone.ID(zoneName: CloudSyncController.zoneName, ownerName: CKCurrentUserDefaultName)
        let recordID = CKRecord.ID(recordName: payload.id, zoneID: zoneID)
        let fresh = CKRecord(recordType: "Timer", recordID: recordID)
        CloudSyncController.applyFields(from: payload, to: fresh)
        _ = try await Self.container.privateCloudDatabase.modifyRecords(saving: [fresh], deleting: [])
        CloudLinkStore.set(CloudLink(timerID: payload.id, recordName: payload.id, zoneName: zoneID.zoneName,
                                     zoneOwnerName: zoneID.ownerName, isOwner: true, shareRecordName: nil))
        TimerStore.save(payload)
        // Another phone pauses it.
        let server = try await Self.container.privateCloudDatabase.record(for: recordID)
        let paused = payload.paused()
        CloudSyncController.applyFields(from: paused, to: server)
        _ = try await Self.container.privateCloudDatabase.modifyRecords(saving: [server], deleting: [], savePolicy: .changedKeys)
        let started = Date()
        let results: [[TimerPayload]] = await withTaskGroup(of: [TimerPayload].self) { group in
            for _ in 0..<3 {
                group.addTask {
                    await withCheckedContinuation { continuation in
                        DispatchQueue.main.async {
                            CloudSyncController.pullChanges { updated, _ in
                                TimerStore.save(contentsOf: updated)
                                continuation.resume(returning: updated)
                            }
                        }
                    }
                }
            }
            var all: [[TimerPayload]] = []
            for await r in group { all.append(r) }
            return all
        }
        let gateFree = CloudSyncController.appPulls.begin({ _, _ in }) .map { CloudSyncController.appPulls.finish($0) == nil } ?? false
        let storedPaused = TimerStore.loadAll().first { $0.id == payload.id }?.isPaused == true
        print("CLASH_GATE completions=\(results.count) gotIt=\(results.map { $0.contains { $0.id == payload.id } }) gateFree=\(gateFree) storedPaused=\(storedPaused) seconds=\(Date().timeIntervalSince(started))")
        #expect(results.count == 3)
        #expect(gateFree)
        #expect(storedPaused, "the stored copy missed the other phone's pause")
        _ = try? await Self.container.privateCloudDatabase.modifyRecords(saving: [], deleting: [recordID])
        TimerStore.delete(id: payload.id)
        CloudLinkStore.remove(timerID: payload.id)
    }

    /// Cost of the cross-process locks on a phone: 1,000 locked writes of a test link
    /// and mark, and 1,000 (unlocked) tag reads.
    private func lockTiming() {
        let id = "lock-timing-\(UUID().uuidString)"
        let link = CloudLink(timerID: id, recordName: id, zoneName: "SharedTimers", zoneOwnerName: CKCurrentUserDefaultName,
                             isOwner: true, shareRecordName: nil)
        var t = Date()
        for _ in 0..<1000 { CloudLinkStore.set(link) }
        let setMs = Date().timeIntervalSince(t) * 1000
        t = Date()
        for i in 0..<1000 { CloudLinkStore.setUndoPending(timerID: id, i % 2 == 0) }
        let markMs = Date().timeIntervalSince(t) * 1000
        t = Date()
        for _ in 0..<1000 { _ = TimerTagStore.load() }
        let tagMs = Date().timeIntervalSince(t) * 1000
        CloudLinkStore.setUndoPending(timerID: id, false)
        CloudLinkStore.remove(timerID: id)
        print("CLASH_LOCKS linkSet1000=\(Int(setMs))ms mark1000=\(Int(markMs))ms tagLoad1000=\(Int(tagMs))ms")
    }

    /// H3 on real iCloud (participant phone): this phone has its own copy of a timer
    /// (same id, e.g. from a snapshot link) and invites someone to it while accepting
    /// the share of that timer. The accept must win: the timer ends linked as a
    /// participant, and no private record or share of this account's is left behind.
    private func h3Race() async throws {
        await diagnose()
        let url = try #require(env["CLASH_SHARE_URL"].flatMap(URL.init(string:)))
        let id = try #require(env["CLASH_TIMER_ID"])
        let copy = TimerPayload(id: id, label: "Clash test", endDate: Date().addingTimeInterval(1800), duration: 1800,
                                alarmEnabled: false, vibrationEnabled: false)
        TimerStore.save(copy)
        // As the app and Messages do: the link carries the timer's id, so the mark is set
        // before the accept starts and cleared when it ends.
        CloudLinkStore.setAcceptInFlight(timerID: id, true)
        async let accepted: TimerPayload? = withCheckedContinuation { continuation in
            CloudSyncController.acceptShare(from: url) {
                CloudLinkStore.setAcceptInFlight(timerID: id, false)
                continuation.resume(returning: $0)
            }
        }
        try await Task.sleep(for: .milliseconds(150))
        let inFlightAtInvite = CloudLinkStore.isAcceptInFlight(timerID: id)
        let outcome = await ShareInvites.createInvite(for: copy, access: .viewOnly, label: "H3", timeout: 30)
        let joined = await accepted
        try await Task.sleep(for: .seconds(2))
        let link = CloudLinkStore.get(timerID: id)
        let zoneID = CKRecordZone.ID(zoneName: CloudSyncController.zoneName, ownerName: CKCurrentUserDefaultName)
        let ownRecord = try? await Self.container.privateCloudDatabase.record(for: CKRecord.ID(recordName: id, zoneID: zoneID))
        var invited = false
        if case .link = outcome { invited = true }
        print("CLASH_H3 inFlightAtInvite=\(inFlightAtInvite) invited=\(invited) joined=\(joined != nil) linkIsOwner=\(link.map { "\($0.isOwner)" } ?? "none") ownRecordLeft=\(ownRecord != nil)")
        #expect(joined != nil)
        #expect(link?.isOwner == false, "the invite took the timer away from the share")
        #expect(ownRecord == nil, "a private copy was left in iCloud")
        if let ownRecord { _ = try? await Self.container.privateCloudDatabase.modifyRecords(saving: [], deleting: [ownRecord.recordID]) }
    }

    /// M1 / F5 on real iCloud: a pause made while an invite is being created reaches
    /// iCloud, and the sync base left behind describes the stored copy.
    private func m1Invite() async throws {
        await diagnose()
        let payload = TimerPayload(label: "Clash test", duration: 1800, alarmEnabled: false, vibrationEnabled: false)
        TimerStore.save(payload)
        let started = Date()
        async let outcome = ShareInvites.createInvite(for: payload, access: .viewOnly, label: "M1", timeout: 30)
        try await Task.sleep(for: .milliseconds(300))
        TimerStore.save(payload.paused())
        let pausedAt = Date().timeIntervalSince(started)
        let result = await outcome
        let doneAt = Date().timeIntervalSince(started)
        var linked = false
        if case .link = result { linked = true }
        let link = try #require(CloudLinkStore.get(timerID: payload.id))
        var server: CKRecord?
        for _ in 0..<50 {
            server = await record(link)
            if server.flatMap(CloudSyncController.makePayload(from:))?.isPaused == true { break }
            try? await Task.sleep(for: .milliseconds(200))
        }
        let serverPayload = server.flatMap(CloudSyncController.makePayload(from:))
        let base = CloudSyncController.SyncBase.load(timerID: payload.id).flatMap(CloudSyncController.makePayload(from:))
        print("CLASH_M1 linked=\(linked) pausedAt=\(String(format: "%.2f", pausedAt)) inviteDone=\(String(format: "%.2f", doneAt)) serverPaused=\(serverPayload?.isPaused == true) lastAction=\(server.flatMap(CloudSyncController.lastActor(from:))?.action ?? "nil") basePaused=\(base.map { "\($0.isPaused)" } ?? "none")")
        #expect(linked)
        #expect(serverPayload?.isPaused == true, "the pause made during the invite never reached iCloud")
        #expect(base == nil || base?.isPaused == true, "a base describing the running copy was left behind")
        if let server { _ = try? await Self.container.privateCloudDatabase.modifyRecords(saving: [], deleting: [server.recordID]) }
        TimerStore.delete(id: payload.id)
        CloudLinkStore.remove(timerID: payload.id)
        CloudSyncController.SyncBase.remove(timerID: payload.id)
    }

    /// Sync F12, owner side: who CloudKit says last changed CLASH_TIMER_ID's record.
    private func actorRead() async throws {
        let id = try #require(env["CLASH_TIMER_ID"])
        let link = try #require(CloudLinkStore.get(timerID: id))
        let record = try #require(await record(link))
        let me = try await Self.container.userRecordID()
        print("CLASH_ACTOR scope=owner-reads me=\(me.recordName) modifier=\(record.lastModifiedUserRecordID?.recordName ?? "nil") creator=\(record.creatorUserRecordID?.recordName ?? "nil") actorName=\(CloudSyncController.lastActor(from: record)?.name ?? "nil")")
    }

    /// Sync F12: what CloudKit reports as a record's last modifier for this person's
    /// own change, against this account's user record id (one phone; the shared role
    /// joins with CLASH_SHARE_URL and changes the owner's record).
    private func actorID() async throws {
        await diagnose()
        let me = try await Self.container.userRecordID()
        if let url = env["CLASH_SHARE_URL"].flatMap(URL.init(string:)) {
            let accepted: TimerPayload? = await withCheckedContinuation { continuation in
                CloudSyncController.acceptShare(from: url) { continuation.resume(returning: $0) }
            }
            let joined = try #require(accepted)
            let link = try #require(CloudLinkStore.get(timerID: joined.id))
            let zoneID = CKRecordZone.ID(zoneName: link.zoneName, ownerName: link.zoneOwnerName)
            let record = try await Self.container.sharedCloudDatabase.record(for: CKRecord.ID(recordName: link.recordName, zoneID: zoneID))
            record["vibrationEnabled"] = true as CKRecordValue
            let (saved, _) = try await Self.container.sharedCloudDatabase.modifyRecords(saving: [record], deleting: [], savePolicy: .changedKeys)
            let back = try #require(try saved[record.recordID]?.get())
            print("CLASH_ACTOR scope=shared me=\(me.recordName) modifier=\(back.lastModifiedUserRecordID?.recordName ?? "nil") creator=\(back.creatorUserRecordID?.recordName ?? "nil")")
            TimerStore.delete(id: joined.id)
            CloudLinkStore.remove(timerID: joined.id)
            return
        }
        let payload = TimerPayload(label: "Actor test", duration: 1800, alarmEnabled: false, vibrationEnabled: false)
        let zoneID = CKRecordZone.ID(zoneName: CloudSyncController.zoneName, ownerName: CKCurrentUserDefaultName)
        let recordID = CKRecord.ID(recordName: payload.id, zoneID: zoneID)
        let fresh = CKRecord(recordType: "Timer", recordID: recordID)
        CloudSyncController.applyFields(from: payload, to: fresh)
        let (saved, _) = try await Self.container.privateCloudDatabase.modifyRecords(saving: [fresh], deleting: [])
        let back = try #require(try saved[recordID]?.get())
        let fetched = try await Self.container.privateCloudDatabase.record(for: recordID)
        print("CLASH_ACTOR scope=private me=\(me.recordName) modifier=\(back.lastModifiedUserRecordID?.recordName ?? "nil") fetchedModifier=\(fetched.lastModifiedUserRecordID?.recordName ?? "nil") creator=\(fetched.creatorUserRecordID?.recordName ?? "nil")")
        _ = try? await Self.container.privateCloudDatabase.modifyRecords(saving: [], deleting: [recordID])
    }

    private func owedRetry() async throws {
        await diagnose()
        let payload = TimerPayload(label: "Clash test", duration: 1800, alarmEnabled: false, vibrationEnabled: false)
        let zoneID = CKRecordZone.ID(zoneName: CloudSyncController.zoneName, ownerName: CKCurrentUserDefaultName)
        let recordID = CKRecord.ID(recordName: payload.id, zoneID: zoneID)
        let fresh = CKRecord(recordType: "Timer", recordID: recordID)
        CloudSyncController.applyFields(from: payload, to: fresh)
        let (saved, _) = try await Self.container.privateCloudDatabase.modifyRecords(saving: [fresh], deleting: [])
        let base = try #require(try saved[recordID]?.get())
        CloudLinkStore.set(CloudLink(timerID: payload.id, recordName: payload.id, zoneName: zoneID.zoneName,
                                     zoneOwnerName: zoneID.ownerName, isOwner: true, shareRecordName: nil))
        CloudSyncController.SyncBase.store(base, timerID: payload.id)
        TimerStore.save(payload)
        try await Task.sleep(for: .seconds(1))
        // Paused here while offline: the push failed, so it's owed.
        let paused = payload.paused()
        TimerStore.save(paused)
        CloudLinkStore.setPushOwed(timerID: payload.id, action: "paused")
        // Another phone turns Vibrate on meanwhile.
        let server = try await Self.container.privateCloudDatabase.record(for: recordID)
        server["vibrationEnabled"] = true as CKRecordValue
        server["updatedAt"] = Date() as CKRecordValue
        _ = try await Self.container.privateCloudDatabase.modifyRecords(saving: [server], deleting: [], savePolicy: .changedKeys)
        // A pull now must not store the server's running copy over the pause.
        let pulled: [TimerPayload] = await withCheckedContinuation { continuation in
            CloudSyncController.pullChanges { updated, _ in continuation.resume(returning: updated) }
        }
        TimerStore.save(contentsOf: pulled)
        let storedPaused = TimerStore.loadAll().first { $0.id == payload.id }?.isPaused == true
        CloudSyncController.retryOwedPushes()
        for _ in 0..<100 where CloudLinkStore.owedPush(timerID: payload.id) != nil {
            try? await Task.sleep(for: .milliseconds(100))
        }
        let after = try #require(CloudSyncController.makePayload(from: try await Self.container.privateCloudDatabase.record(for: recordID)))
        print("CLASH_OWED pulledSkipped=\(!pulled.contains { $0.id == payload.id }) storedPaused=\(storedPaused) owedCleared=\(CloudLinkStore.owedPush(timerID: payload.id) == nil) serverPaused=\(after.isPaused) serverVib=\(after.vibrationEnabled)")
        #expect(storedPaused)
        #expect(after.isPaused, "the owed pause never reached iCloud")
        #expect(after.vibrationEnabled, "the re-send undid the other phone's Vibrate")
        _ = try? await Self.container.privateCloudDatabase.modifyRecords(saving: [], deleting: [recordID])
        TimerStore.delete(id: payload.id)
        CloudLinkStore.remove(timerID: payload.id)
    }

    private func inviteDeleted() async {
        await diagnose()
        let payload = TimerPayload(label: "Clash test", duration: 1800, alarmEnabled: false, vibrationEnabled: false)
        TimerStore.save(payload)
        TimerStore.delete(id: payload.id)
        let outcome = await ShareInvites.createInvite(for: payload, access: .viewOnly, label: "Deleted", timeout: 30)
        let recordID = CKRecord.ID(recordName: payload.id, zoneID: CKRecordZone.ID(zoneName: CloudSyncController.zoneName, ownerName: CKCurrentUserDefaultName))
        let onServer = (try? await Self.container.privateCloudDatabase.record(for: recordID)) != nil
        print("CLASH_INVITE_DELETED outcome=\(self.outcome(outcome)) recordOnServer=\(onServer) linked=\(CloudLinkStore.get(timerID: payload.id) != nil)")
        if case .failed = outcome {} else { Issue.record("an invite was made for a deleted timer") }
        #expect(!onServer)
    }

    private func sleep(until date: Date) async {
        let wait = date.timeIntervalSinceNow
        if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
    }

    private func record(_ link: CloudLink) async -> CKRecord? {
        let database = link.isOwner ? Self.container.privateCloudDatabase : Self.container.sharedCloudDatabase
        let id = CKRecord.ID(recordName: link.recordName, zoneID: CKRecordZone.ID(zoneName: link.zoneName, ownerName: link.zoneOwnerName))
        return try? await database.record(for: id)
    }

    private func serverPayload(_ link: CloudLink) async -> TimerPayload? {
        await record(link).flatMap(CloudSyncController.makePayload(from:))
    }

    private func serverState(_ link: CloudLink) async -> (TimerPayload, (name: String, action: String)?)? {
        guard let record = await record(link), let payload = CloudSyncController.makePayload(from: record) else { return nil }
        return (payload, CloudSyncController.lastActor(from: record))
    }
}
