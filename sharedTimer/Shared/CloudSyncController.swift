//
//  CloudSyncController.swift
//  Shared
//
//  Live sync for shared timers, on top of the local TimerStore/App-Group model — see
//  CLAUDE.md's Phase 1 roadmap plan. One CKShare per timer, rooted at a custom "Timer"
//  CKRecord in a single custom zone ("SharedTimers") in the owner's private database.
//  `share.publicPermission = .readWrite` — anyone holding the link can accept and write,
//  no participant lookup, no sign-up beyond the iCloud login already on the device.
//
//  Two structural invariants a future edit must not violate:
//
//  1. NEVER call anything in this file from inside TimerStore.swift. TimerStore is
//     compiled into the Widget target, which must never touch the network from a
//     timeline-provider render pass. This file is compiled only into sharedTimer and
//     sharedTimerMessages — the two targets that actually mutate timers a person is
//     looking at.
//  2. Push-up is always an explicit, separate call at each mutation call site (see
//     ContentView.apply()/delete(), MessagesViewController.persist()) — the same pattern
//     NotificationScheduler/LiveActivityController already follow, never folded into
//     TimerStore.save() itself. If a receive-path write (pullChanges → TimerStore.save())
//     also triggered pushUp automatically, that would echo every remote change straight
//     back to the server. Keeping push-up structural, not automatic, prevents that loop.
//
//  A timer with no CloudLink entry is purely local — pre-CloudKit timers, timers that
//  were never shared, or timers whose share creation failed and fell back to a plain
//  link. Every function below treats that absence as a normal, silent no-op state, the
//  same way TimerPayload's own tolerant decode treats a missing `kind` as `.timer`.
//

import CloudKit
import Foundation
import os

enum CloudSyncController {
    private static let appGroupID = "group.com.lokesh.sharedTimer"
    static let zoneName = "SharedTimers"
    /// Versioned: a device that registered an earlier subscription (silent only, then a
    /// fixed-language alert) must save it again (v3). A stale "done" flag would skip it.
    private static let subscriptionsRegisteredKey = "cloudSubscriptionsRegistered.v3"

    /// The visible change alert's text. Sent as a key, resolved on the receiving phone.
    static let changeAlertKey = "A shared timer changed."
    static var changeAlertText: String { String(localized: "A shared timer changed.") }
    static let recordType = "Timer"

    /// Explicit, not `CKContainer.default()`. `.default()` resolves the container from
    /// the `com.apple.developer.icloud-container-identifiers` entitlement array at
    /// runtime — reliable in the main app, but observed failing inside the Messages
    /// extension's sandbox: it silently fell back to CloudKit's own undocumented
    /// last-resort default, `"iCloud." + bundle identifier`
    /// (`iCloud.com.lokesh.sharedTimer.sharedTimerMessages`, which doesn't exist as a
    /// real container — "Bad Container" (5/1014)), even with the entitlement correctly
    /// present in the source file, Xcode's Signing & Capabilities, and the container
    /// correctly enabled on the App ID in the Developer Portal. Naming it explicitly
    /// bypasses whatever that lookup is doing wrong in an extension context.
    static let container = CKContainer(identifier: "iCloud.com.lokesh.sharedTimer")

    private static var groupDefaults: UserDefaults? {
        UserDefaults(suiteName: appGroupID)
    }

    /// The two CloudKit databases a device's timers can live in: this device's own
    /// private database (timers it created), or its shared database (timers it was
    /// invited into). `CKQuerySubscription` doesn't work on the shared database, so both
    /// sides of sync use the change-token-based database/zone APIs uniformly instead.
    private enum SyncScope: String, CaseIterable {
        case owner
        case participant

        var database: CKDatabase {
            switch self {
            case .owner: return CloudSyncController.container.privateCloudDatabase
            case .participant: return CloudSyncController.container.sharedCloudDatabase
            }
        }
    }

    // MARK: - Zone

    /// Always actually calls through to CloudKit — no local "already ensured" cache.
    /// `CKModifyRecordZonesOperation` saving a zone that already exists is a documented
    /// safe no-op, so the round trip this costs is cheap and reliable. A previous local
    /// cache (set once after the first success, keyed in App Group `UserDefaults`) went
    /// stale after `CKContainer.default()` was replaced with an explicit `container`
    /// (see its doc comment) — the flag had been set `true` against whatever container
    /// `.default()` resolved to at the time, then kept short-circuiting every later call
    /// even once the target container changed, producing "Zone Not Found" (26/2036)
    /// errors that looked like a fresh bug. Don't reintroduce caching here.
    static func ensureZoneExists(completion: @escaping (Bool) -> Void) {
        let zone = CKRecordZone(zoneName: zoneName)
        let operation = CKModifyRecordZonesOperation(recordZonesToSave: [zone], recordZoneIDsToDelete: nil)
        operation.modifyRecordZonesResultBlock = { result in
            switch result {
            case .success:
                completion(true)
            case .failure(let error):
                log("ensureZoneExists failed: \(error)")
                completion(false)
            }
        }
        container.privateCloudDatabase.add(operation)
    }

    // MARK: - Push subscriptions (main app only — the Messages extension never receives push)

    /// Registers one silent `CKDatabaseSubscription` per database (private + shared).
    /// Main-app-only: called from `AppDelegate.didFinishLaunchingWithOptions`.
    /// `CKQuerySubscription` doesn't work on the shared database, which is why this is a
    /// database subscription rather than one scoped to the Timer record type.
    static func registerSubscriptionsIfNeeded() {
        // Never in the test host: on the owner's phone it shares the App Group with the
        // real app, and a test build may talk to the other iCloud environment. If that
        // environment's user id differs, `checkAccount` would see an "account change" and
        // drop every CloudLink of the person's real timers.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        checkAccount { registerSubscriptionsNow() }
    }

    private static let accountUserKey = "cloudAccountUserRecordName"
    /// This process has run `checkAccount` once (`pullChanges` waits for it).
    private static let accountChecked = OSAllocatedUnfairLock(initialState: false)

    /// The app's extra account-change cleanup (Ask to Join requests, which live in
    /// ShareInvites, not compiled into the notification service). Installed by AppDelegate.
    nonisolated(unsafe) static var accountChanged: (() -> Void)?

    /// Signed in to a different Apple ID: everything this device kept for iCloud —
    /// subscriptions flag, change tokens, links, sync bases — belongs to the old account.
    /// Kept, it registered no subscription in the new account (no change alerts) and
    /// pointed pushes at the old account's zones, which failed silently. Timers stay on
    /// this phone as local ones. Main app: at launch and on `CKAccountChanged`.
    /// Runs `go` once this process's first account check answered, or after 10 s,
    /// whichever comes first. Only an account actually read counts as checked; a caller
    /// that went ahead without it waits again next time. Signed out or offline, what
    /// follows fails anyway. At once in the test host, which skips the check.
    static func whenAccountChecked(_ go: @escaping () -> Void) {
        if accountChecked.withLock({ $0 }) || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return go()
        }
        let once = OSAllocatedUnfairLock(initialState: false)
        let run = { (read: Bool) in
            guard once.withLock({ ran in defer { ran = true }; return !ran }) else { return }
            if read { accountChecked.withLock { $0 = true } }
            go()
        }
        checkAccount(reporting: run)
        DispatchQueue.global().asyncAfter(deadline: .now() + 10) { run(false) }
    }

    static func checkAccount(completion: @escaping () -> Void = {}) {
        checkAccount(reporting: { _ in completion() })
    }

    /// `read` is false when the account couldn't be read (signed out, offline).
    static func checkAccount(reporting: @escaping (_ read: Bool) -> Void) {
        let completion = { reporting(true) }
        container.fetchUserRecordID { recordID, _ in
            // Signed out or offline: leave everything as it is.
            guard let name = recordID?.recordName else { return reporting(false) }
            let previous = groupDefaults?.string(forKey: accountUserKey)
            // The new name is stored after the reset: stored first, a process ended in
            // between skipped the reset for good (sync audit #11).
            if previous == nil { groupDefaults?.set(name, forKey: accountUserKey) }
            if let previous, previous != name {
                log("iCloud account changed — resetting links, tokens and subscriptions")
                groupDefaults?.removeObject(forKey: subscriptionsRegisteredKey)
                clearingTokensFromOutside {
                    for key in storedTokenKeys() where key.hasPrefix("zoneChangeToken.") || key.hasPrefix("dbChangeToken.") {
                        clearToken(key: key)
                    }
                }
                for id in CloudLinkStore.all().keys {
                    CloudLinkStore.remove(timerID: id)
                    SyncBase.remove(timerID: id)
                }
                forgetHeardRequests(timerID: nil)
                // Offers remembered for the old Apple ID: re-offered, their accept would
                // run on the new one (audit 2026-12-20).
                UnansweredOffers.removeAll()
                CloudLinkStore.forgetQueuedWorkAfterAccountChange()
                groupDefaults?.set(name, forKey: accountUserKey)
                accountChanged?()
                DispatchQueue.main.async { NotificationCenter.default.post(name: sharingChanged, object: nil) }
            }
            completion()
        }
    }

    /// Re-registered weekly (audit 2026-12-17, sync F8): a subscription iCloud lost (an
    /// account or environment reset) was never saved again, and change alerts stopped
    /// for good. Saving one that exists replaces it, so the re-check is harmless. Older
    /// builds stored `true` here, which reads as 1 s past 1970: due once.
    static let subscriptionsRecheckEvery: TimeInterval = 7 * 86_400
    static func subscriptionsDue(registeredAt: TimeInterval, now: Date = Date()) -> Bool {
        registeredAt <= 0 || now.timeIntervalSince1970 - registeredAt >= subscriptionsRecheckEvery
    }

    private static func registerSubscriptionsNow() {
        guard subscriptionsDue(registeredAt: groupDefaults?.double(forKey: subscriptionsRegisteredKey) ?? 0) else { return }

        let group = DispatchGroup()
        var allOK = true
        for scope in SyncScope.allCases {
            group.enter()
            let subscription = CKDatabaseSubscription(subscriptionID: "sharedTimer.\(scope.rawValue)")
            let notificationInfo = CKSubscription.NotificationInfo()
            notificationInfo.shouldSendContentAvailable = true
            // A visible alert too: iOS delivers it reliably (silent pushes alone are
            // throttled, delayed, and never reach an app swiped away), and it usually
            // wakes the app to apply the change. A database subscription can only send
            // fixed text, so the notification service extension rewrites it ("Sam paused
            // Pasta") — mutable content lets it. Subscriptions are per iCloud account,
            // not per device, so the text is a localization key each receiving phone
            // resolves in its own language (`changeAlertText` keeps it in the catalog).
            notificationInfo.alertLocalizationKey = changeAlertKey
            notificationInfo.shouldSendMutableContent = true
            subscription.notificationInfo = notificationInfo

            let operation = CKModifySubscriptionsOperation(subscriptionsToSave: [subscription], subscriptionIDsToDelete: nil)
            operation.modifySubscriptionsResultBlock = { result in
                if case .failure(let error) = result {
                    log("registerSubscriptionsIfNeeded(\(scope.rawValue)) failed: \(error)")
                    allOK = false
                }
                group.leave()
            }
            scope.database.add(operation)
        }
        group.notify(queue: .main) {
            if allOK { groupDefaults?.set(Date().timeIntervalSince1970, forKey: subscriptionsRegisteredKey) }
        }
    }

    // MARK: - Create & share

    /// Creates the Timer record + CKShare and returns the share URL to send, or nil on
    /// any failure/timeout. Self-contained timeout (default 4s) — callers (the Messages
    /// compose flow) don't need their own race logic; on nil, send today's plain link.
    static func createShare(for payload: TimerPayload, timeout: TimeInterval = 4, completion: @escaping (URL?) -> Void) {
        var didComplete = false
        let completeOnce: (URL?) -> Void = { url in
            DispatchQueue.main.async {
                guard !didComplete else { return }
                didComplete = true
                completion(url)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
            completeOnce(nil)
        }

        // Reuse a timer's existing share (owner or participant); CloudKit permits
        // only one share per root record. A failed lookup falls back to the snapshot.
        if let link = CloudLinkStore.get(timerID: payload.id) {
            // A cached URL answers at once; the fetch below still runs to refresh it.
            if let cached = CloudLinkStore.shareURL(timerID: payload.id) { completeOnce(cached) }
            fetchRecord(for: payload) { record, database in
                let zone = CKRecordZone.ID(zoneName: link.zoneName, ownerName: link.zoneOwnerName)
                let shareID = record?.share?.recordID ?? link.shareRecordName.map { CKRecord.ID(recordName: $0, zoneID: zone) }
                guard let shareID else {
                    // A timer that only syncs between this person's devices (owner
                    // record, no share yet): no share to reuse. New shares are per-person
                    // invites (`ShareInvites.createInvite`), never one anyone can change.
                    return completeOnce(nil)
                }
                database.fetch(withRecordID: shareID) { share, _ in
                    let url = (share as? CKShare)?.url
                    if let url { CloudLinkStore.setShareURL(url, timerID: payload.id) }
                    completeOnce(url)
                }
            }
            return
        }

        // Not shared: the snapshot link. A new share is made only as an invite.
        log("createShare(\(payload.id)): not shared, sending the snapshot")
        completeOnce(nil)
    }

    // MARK: - Who can change a shared timer

    /// The share sheet's and Messages' choice. It lives in the CKShare's public permission,
    /// so iCloud enforces it for everyone who opens the link. It is one setting per timer;
    /// that switching it also switches people already on the share (as Manage Sharing's
    /// switch does) is expected but not yet seen on two phones.
    enum ShareAccess: Equatable {
        case canChange, viewOnly

        var permission: CKShare.ParticipantPermission { self == .viewOnly ? .readOnly : .readWrite }

        init?(_ permission: CKShare.ParticipantPermission) {
            switch permission {
            case .readWrite: self = .canChange
            case .readOnly: self = .viewOnly
            default: return nil
            }
        }
    }

    /// A live link and the permission its share has on the server afterwards (nil when the
    /// share has no public permission, e.g. one set up by invitation only).
    struct PreparedShare: Equatable {
        let url: URL
        let access: ShareAccess?
    }

    enum ShareAction: Equatable {
        /// No record in iCloud yet: create it and its share in one save.
        case create(ShareAccess)
        /// This person's own synced record, not shared yet: attach a share.
        case attach(ShareAccess)
        /// The share exists and nothing needs changing (or nothing was asked).
        case keep
        /// The owner asked for the other permission.
        case change(to: ShareAccess)
        /// Someone else's timer: only its owner decides who can change it.
        case refuse
    }

    /// What `prepareShare` does. `current` is the share's permission as just fetched.
    static func shareAction(link: CloudLink?, hasShare: Bool, current: ShareAccess?, requested: ShareAccess?) -> ShareAction {
        guard let link else { return .create(requested ?? .canChange) }
        guard hasShare else { return link.isOwner ? .attach(requested ?? .canChange) : .refuse }
        guard let requested, requested != current else { return .keep }
        return link.isOwner ? .change(to: requested) : .refuse
    }

    /// The share sheet's live link, with the permission iCloud confirmed. Unlike
    /// `createShare` it never answers from the cached URL: the URL is the same whichever
    /// permission the share has, so a cached answer could label a link wrongly. nil means
    /// no confirmed live link: a failure, a refused change on someone else's share, or the
    /// timeout — after which a save may still land, so callers prepare again instead of
    /// assuming either outcome.
    static func prepareShare(for payload: TimerPayload, access requested: ShareAccess?, timeout: TimeInterval = 8,
                             completion: @escaping (PreparedShare?) -> Void) {
        var didComplete = false
        let completeOnce: (PreparedShare?) -> Void = { result in
            DispatchQueue.main.async {
                guard !didComplete else { return }
                didComplete = true
                completion(result)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { completeOnce(nil) }
        let confirmed: (CKShare?) -> Void = { share in
            guard let share, let url = share.url else { return completeOnce(nil) }
            CloudLinkStore.setShareURL(url, timerID: payload.id)
            if CloudLinkStore.get(timerID: payload.id)?.isOwner == true {
                CloudLinkStore.setShareViewOnly(share.publicPermission == .readOnly, timerID: payload.id)
            }
            completeOnce(PreparedShare(url: url, access: ShareAccess(share.publicPermission)))
        }

        guard let link = CloudLinkStore.get(timerID: payload.id) else {
            if case .create(let access) = shareAction(link: nil, hasShare: false, current: nil, requested: requested) {
                createNewShare(for: payload, access: access, completion: confirmed)
            }
            return
        }
        fetchRecord(for: payload) { record, database in
            let zone = CKRecordZone.ID(zoneName: link.zoneName, ownerName: link.zoneOwnerName)
            guard let shareID = record?.share?.recordID ?? link.shareRecordName.map({ CKRecord.ID(recordName: $0, zoneID: zone) }) else {
                if case .attach(let access) = shareAction(link: link, hasShare: false, current: nil, requested: requested), let record {
                    return shareExistingRecord(record, payload: payload, access: access, completion: confirmed)
                }
                return completeOnce(nil)
            }
            database.fetch(withRecordID: shareID) { fetched, error in
                guard let share = fetched as? CKShare else {
                    log("prepareShare(\(payload.id)) share fetch failed: \(String(describing: error))")
                    return completeOnce(nil)
                }
                // An invites share (ShareInvites): one permission for everyone would turn
                // it public and remove every person on it. Its people are managed per person.
                guard share.publicPermission != .none else {
                    log("prepareShare(\(payload.id)) skipped: per-person share")
                    return completeOnce(nil)
                }
                switch shareAction(link: link, hasShare: true, current: ShareAccess(share.publicPermission), requested: requested) {
                case .keep:
                    confirmed(share)
                case .change(let access):
                    share.publicPermission = access.permission
                    let operation = CKModifyRecordsOperation(recordsToSave: [share], recordIDsToDelete: nil)
                    // Just fetched, so this only refuses if the share changed meanwhile
                    // (Manage Sharing on another device): prepare again rather than overwrite.
                    operation.savePolicy = .ifServerRecordUnchanged
                    var saved: CKShare?
                    operation.perRecordSaveBlock = { _, result in
                        switch result {
                        case .success(let record): saved = record as? CKShare
                        case .failure(let error): log("prepareShare(\(payload.id)) permission change failed: \(error)")
                        }
                    }
                    operation.modifyRecordsResultBlock = { _ in
                        confirmed(saved)
                        if saved != nil {
                            DispatchQueue.main.async { NotificationCenter.default.post(name: sharingChanged, object: payload.id) }
                        }
                    }
                    database.add(operation)
                case .create, .attach, .refuse:
                    completeOnce(nil)
                }
            }
        }
    }

    /// Creates the Timer record and its CKShare with `access` in one save, and reports the
    /// share as the server saved it (nil on any failure). No timeout of its own.
    private static func createNewShare(for payload: TimerPayload, access: ShareAccess, completion: @escaping (CKShare?) -> Void) {
        ensureZoneExists { ok in
            guard ok else { completion(nil); return }

            let zoneID = CKRecordZone.ID(zoneName: zoneName, ownerName: CKCurrentUserDefaultName)
            let recordID = CKRecord.ID(recordName: payload.id, zoneID: zoneID)
            let record = CKRecord(recordType: recordType, recordID: recordID)
            applyFields(from: payload, to: record)

            applyAttribution(action: "created", to: record)

            let share = CKShare(rootRecord: record)
            share.publicPermission = access.permission
            share[CKShare.SystemFieldKey.title] = payload.label as CKRecordValue

            let operation = CKModifyRecordsOperation(recordsToSave: [record, share], recordIDsToDelete: nil)
            operation.savePolicy = .changedKeys
            // `share.url` is nil on this local instance even after a successful save —
            // `modifyRecordsResultBlock` only reports overall success/failure, it never
            // updates the records you passed in. The server-assigned fields (including
            // the share URL) only exist on the record `perRecordSaveBlock` hands back.
            var savedShare: CKShare?
            var shareRecordError: Error?
            operation.perRecordSaveBlock = { recordID, result in
                if recordID == record.recordID, case .success(let saved) = result {
                    SyncBase.storeIfDescribesStored(saved, timerID: payload.id)
                }
                guard recordID == share.recordID else { return }
                switch result {
                case .success(let saved):
                    savedShare = saved as? CKShare
                case .failure(let error):
                    // The overall operation can still report success even when the
                    // share record specifically failed to save (e.g. the root record
                    // already has a share — CloudKit allows only one per record) — this
                    // is the only place that per-record failure is visible. Captured
                    // rather than logged immediately so it survives into the nil-url
                    // message below instead of being overwritten by it (this callback
                    // fires before modifyRecordsResultBlock, and `log` only keeps the
                    // latest message for the on-screen diagnostic).
                    shareRecordError = error
                }
            }
            operation.modifyRecordsResultBlock = { result in
                switch result {
                case .success:
                    guard let url = savedShare?.url else {
                        if let shareRecordError {
                            log("createShare(\(payload.id)) share record save failed: \(shareRecordError)")
                        } else {
                            log("createShare(\(payload.id)) succeeded but share.url was nil")
                        }
                        completion(nil)
                        return
                    }
                    // A participant who left and now shares the timer themselves owns this
                    // new share; the old "left" mark would make pullChanges drop it.
                    CloudLinkStore.clearLeft(timerID: payload.id)
                    CloudLinkStore.set(CloudLink(
                        timerID: payload.id,
                        recordName: payload.id,
                        zoneName: zoneName,
                        zoneOwnerName: CKCurrentUserDefaultName,
                        isOwner: true,
                        shareRecordName: share.recordID.recordName
                    ))
                    CloudLinkStore.setShareURL(url, timerID: payload.id)
                    // Newly shared: an open detail screen shows its Manage Sharing button.
                    DispatchQueue.main.async { NotificationCenter.default.post(name: sharingChanged, object: payload.id) }
                    completion(savedShare)
                case .failure(let error):
                    log("createShare(\(payload.id)) modifyRecords failed: \(error)")
                    completion(nil)
                }
            }
            container.privateCloudDatabase.add(operation)
        }
    }

    // MARK: - Accept

    /// Called by the main app's `onOpenURL` and the Messages extension's bubble-open
    /// path when an incoming link carries a `ckshare` param. Accepts programmatically
    /// via CKFetchShareMetadataOperation +
    /// CKAcceptSharesOperation — never relies on the scene-delegate
    /// `userDidAcceptCloudKitShareWith` callback, since the raw icloud.com share URL is
    /// never the tappable link a recipient sees.
    /// A per-person share this account isn't on (a used or cancelled invite, or the plain
    /// link someone forwarded): the person can only ask the owner to let them in.
    struct AccessRequestNeeded: Equatable, Identifiable {
        let shareURL: URL
        let timerID: String
        let label: String
        let ownerName: String?
        var id: String { timerID }

        /// CloudKit may leave the share's root record out of the metadata, which leaves
        /// `timerID` empty; the link's own timer id is used then (1.0.13 B8).
        func withTimerID(fallback: String) -> AccessRequestNeeded {
            guard timerID.isEmpty else { return self }
            return AccessRequestNeeded(shareURL: shareURL, timerID: fallback, label: label, ownerName: ownerName)
        }
    }

    /// `needsRequest` is called (before `completion(nil)`) when the share can't be joined
    /// with this link but the owner can be asked (ShareInvites.requestAccess).
    /// The same CloudKit record. Both owner-side is the same record whatever the zone's
    /// owner is called (`__defaultOwner__` in a stored link, the account's record name in
    /// share metadata).
    static func sameRecord(_ a: CloudLink, _ b: CloudLink) -> Bool {
        a.recordName == b.recordName && a.zoneName == b.zoneName
            && (a.zoneOwnerName == b.zoneOwnerName || (a.isOwner && b.isOwner))
    }

    /// Timers this process's accepts joined (the account wasn't on the share before):
    /// only such a join may be undone by leaving when the person then says Not Now
    /// (owner's pick 1A, 2026-12-20). Leaving is account-wide, so a share this Apple ID
    /// had already joined (on another device, or earlier) is only hidden. The app also
    /// keeps it across launches (UnansweredOffers.joined).
    private static let freshJoins = OSAllocatedUnfairLock(initialState: Set<String>())
    static func joinedByThisAccept(_ timerID: String) -> Bool { freshJoins.withLock { $0.contains(timerID) } }
    static func forgetFreshJoin(_ timerID: String) { _ = freshJoins.withLock { $0.remove(timerID) } }

    /// `failed`: called before `completion(nil)` with whether trying again later can
    /// work (offline, iCloud busy). A share that's gone, or a link this phone can't use,
    /// is not retried: retried, it kept the copy from being invited from or uploaded for
    /// two weeks (cross-check of M6).
    /// `joinedFresh`: called before `completion` when this accept joined a share the
    /// account wasn't on. `checkedMembership`: whether the account was already on the
    /// share, as iCloud said before the accept runs (off the main queue).
    /// - `stillWanted`: asked (on any thread) just before an accept would join a share the
    ///   account isn't on. False stops it there: `withheld`, then `completion(nil)`. An
    ///   accept still in flight when the person declines (Not Now, a second link) must
    ///   not join: it joined, and the decline then left the share (audit 2026-12-20 #1,
    ///   found by reading). Never asked for a share the account is already on: that
    ///   accept joins nothing.
    static func acceptShare(from url: URL, needsRequest: ((AccessRequestNeeded) -> Void)? = nil,
                            failed: ((_ retryable: Bool) -> Void)? = nil,
                            joinedFresh: (() -> Void)? = nil,
                            checkedMembership: ((_ wasMember: Bool) -> Void)? = nil,
                            stillWanted: (() -> Bool)? = nil,
                            withheld: (() -> Void)? = nil,
                            followedElsewhere: (() -> Void)? = nil,
                            shareGone: (() -> Void)? = nil,
                            completion: @escaping (TimerPayload?) -> Void) {
        let metadataOp = CKFetchShareMetadataOperation(shareURLs: [url])
        metadataOp.shouldFetchRootRecord = true
        // Set once a per-share result arrives; an operation that fails outright (no
        // account, offline) never reaches that block and must still call back.
        let lock = NSLock()
        var gotShareResult = false

        metadataOp.perShareMetadataResultBlock = { _, result in
            lock.lock(); gotShareResult = true; lock.unlock()
            guard case .success(let metadata) = result else {
                if case .failure(let error) = result {
                    log("acceptShare fetchMetadata failed: \(error)")
                    if acceptFailureShareGone(error) { shareGone?() }
                    failed?(acceptFailureRetryable(error))
                } else {
                    failed?(false)
                }
                completion(nil)
                return
            }
            // Not a member and no way in with this link (seen on a used or cancelled
            // invite and on a per-person share's plain link: role and status unknown).
            // A non-member reads the share's public permission as unknown (seen on device),
            // so the test is "not an everyone-on-the-link share".
            let isPublic = metadata.share.publicPermission == .readOnly || metadata.share.publicPermission == .readWrite
            if !isPublic, metadata.participantRole == .unknown, metadata.participantStatus != .accepted {
                let name = metadata.ownerIdentity.nameComponents
                    .map { PersonNameComponentsFormatter.localizedString(from: $0, style: .short) }
                    .flatMap { $0.isEmpty ? nil : $0 }
                let title = metadata.share[CKShare.SystemFieldKey.title] as? String
                needsRequest?(AccessRequestNeeded(shareURL: url, timerID: metadata.hierarchicalRootRecordID?.recordName ?? "",
                                                  label: title ?? "", ownerName: name))
                log("acceptShare: not a member of this share; asking is possible")
                completion(nil)
                return
            }
            guard let rootRecord = metadata.rootRecord, let payload = makePayload(from: rootRecord) else {
                log("acceptShare metadata resolved but rootRecord was missing or unparseable")
                failed?(false)
                completion(nil)
                return
            }

            let zoneID = rootRecord.recordID.zoneID
            let link = CloudLink(
                timerID: payload.id,
                recordName: rootRecord.recordID.recordName,
                zoneName: zoneID.zoneName,
                zoneOwnerName: zoneID.ownerName,
                isOwner: metadata.participantRole == .owner,
                // Participants keep it too: a permission change arrives as this CKShare
                // record in zone changes, and this is how it maps back to the timer.
                shareRecordName: metadata.share.recordID.recordName
            )

            // This phone already follows a different record with this timer id: copies
            // keep the original id, so someone's invite to their copy of a timer this
            // person shares replaced the link to their own share, and their phone stopped
            // following it (audit 2026-12-19, sharing H1). The existing link wins.
            if let existing = CloudLinkStore.get(timerID: payload.id), !Self.sameRecord(existing, link) {
                log("acceptShare(\(payload.id)): already linked to another record; not joining")
                // Told apart from a share that's gone: the person can do something about
                // it (deeper audit P2).
                followedElsewhere?()
                failed?(false)
                completion(nil)
                return
            }
            // The sharer re-opening their own link — already owns it, nothing to accept.
            guard metadata.participantRole != .owner else {
                CloudLinkStore.clearLeft(timerID: payload.id)
                CloudLinkStore.set(link)
                TimerStore.setReadOnly(id: payload.id, false)
                completion(payload)
                return
            }
            let readOnly = metadata.participantPermission == .readOnly
            let ownerName = metadata.ownerIdentity.nameComponents
                .map { PersonNameComponentsFormatter.localizedString(from: $0, style: .short) }
                .flatMap { $0.isEmpty ? nil : $0 }

            let wasOnShare = metadata.participantStatus == .accepted
            OfferTrace.note(payload.id, "metadata wasOnShare=\(wasOnShare) status=\(metadata.participantStatus.rawValue)")
            checkedMembership?(wasOnShare)
            debugHold(payload.id, at: "beforeGate", unless: wasOnShare)
            if !wasOnShare, let stillWanted, !stillWanted() {
                OfferTrace.note(payload.id, "withheld")
                log("acceptShare(\(payload.id)): declined before it joined; not joining")
                withheld?()
                completion(nil)
                return
            }
            debugHold(payload.id, at: "afterGate", unless: wasOnShare)
            let acceptOp = CKAcceptSharesOperation(shareMetadatas: [metadata])
            acceptOp.acceptSharesResultBlock = { result in
                switch result {
                case .success:
                    OfferTrace.note(payload.id, "accepted joinedNow=\(!wasOnShare)")
                    // Only a join this accept made. Never cleared here: a second tap of the
                    // link racing the first read "already on it" and wiped the first's
                    // mark. Each new offer clears it instead (ContentView.handleIncoming).
                    if !wasOnShare {
                        _ = freshJoins.withLock { $0.insert(payload.id) }
                        joinedFresh?()
                    }
                    debugHold(payload.id, at: "afterJoin", unless: wasOnShare)
                    // Opening the link again is an explicit re-join.
                    CloudLinkStore.clearLeft(timerID: payload.id)
                    // The accepted record is the copy every caller stores (or, for a change
                    // made during the accept, pushes on top of). Without it the first push
                    // had no base and copied every field over the server's record, undoing
                    // a change someone else made since (audit 2026-12-17, sync F4).
                    // Only a first join: a phone already on the share (a re-tapped link)
                    // keeps its own base, since its stored copy may be older than this
                    // record and a change it pushes must not carry that difference.
                    if acceptWritesBase(existing: SyncBase.load(timerID: payload.id), accepted: rootRecord) {
                        SyncBase.store(rootRecord, timerID: payload.id)
                    }
                    CloudLinkStore.set(link)
                    TimerStore.setReadOnly(id: payload.id, readOnly)
                    rememberOwnerName(ownerName, timerID: payload.id)
                    completion(payload)
                case .failure(let error):
                    log("acceptShare(\(payload.id)) CKAcceptSharesOperation failed: \(error)")
                    OfferTrace.note(payload.id, "acceptFailed \((error as? CKError)?.code.rawValue ?? -1)")
                    if acceptFailureShareGone(error) { shareGone?() }
                    failed?(acceptFailureRetryable(error))
                    completion(nil)
                }
            }
            container.add(acceptOp)
        }
        metadataOp.fetchShareMetadataResultBlock = { result in
            if case .failure(let error) = result {
                log("acceptShare fetchShareMetadataResultBlock failed: \(error)")
            }
            lock.lock(); let handled = gotShareResult; lock.unlock()
            if !handled {
                if case .failure(let error) = result {
                    if acceptFailureShareGone(error) { shareGone?() }
                    failed?(acceptFailureRetryable(error))
                } else { failed?(false) }
                completion(nil)
            }
        }
        container.add(metadataOp)
    }

    /// DEBUG only. `-DebugAcceptDelay <s>` (with `-DebugAcceptStage beforeGate|afterGate|afterJoin`,
    /// default beforeGate) holds a joining accept at that point, so a device test can
    /// answer the offer while it's in flight (it otherwise lands in 2-4 s).
    private static func debugHold(_ timerID: String, at stage: String, unless wasOnShare: Bool) {
        #if DEBUG
        let hold = UserDefaults.standard.double(forKey: "DebugAcceptDelay")
        let wanted = UserDefaults.standard.string(forKey: "DebugAcceptStage") ?? "beforeGate"
        guard hold > 0, !wasOnShare, wanted == stage else { return }
        OfferTrace.note(timerID, "debugHold \(stage) \(hold)")
        Thread.sleep(forTimeInterval: min(hold, 30))
        #endif
    }

    /// Whether this account is on a share, read from its link without accepting it.
    enum ShareMembership: Equatable { case member, notMember, gone, unknown }

    /// Reads the share's metadata only: never joins (an offer declined offline is settled
    /// by this, audit 2026-12-20 #1). The person's own share reads as not a member:
    /// there's nothing to leave.
    static func shareMembership(from url: URL, completion: @escaping (ShareMembership) -> Void) {
        let op = CKFetchShareMetadataOperation(shareURLs: [url])
        op.shouldFetchRootRecord = false
        let lock = NSLock()
        var answered = false
        let answer = { (membership: ShareMembership) in
            lock.lock(); let first = !answered; answered = true; lock.unlock()
            if first { completion(membership) }
        }
        op.perShareMetadataResultBlock = { _, result in
            switch result {
            case .success(let metadata):
                answer(metadata.participantRole != .owner && metadata.participantStatus == .accepted ? .member : .notMember)
            case .failure(let error):
                log("shareMembership failed: \(error)")
                answer(acceptFailureShareGone(error) ? .gone : .unknown)
            }
        }
        op.fetchShareMetadataResultBlock = { result in
            if case .failure(let error) = result { answer(acceptFailureShareGone(error) ? .gone : .unknown) }
            else { answer(.unknown) }
        }
        container.add(op)
    }

    /// Whether a failed accept says the share itself is gone (stopped, deleted for
    /// everyone): only the errors that say so. Any other refusal isn't told as "no longer
    /// shared" (deeper audit, review of P4/P6). Pure.
    static func acceptFailureShareGone(_ error: Error) -> Bool {
        guard let ck = error as? CKError else { return false }
        if ck.code == .partialFailure, let inner = ck.partialErrorsByItemID?.values, !inner.isEmpty {
            return inner.allSatisfy { acceptFailureShareGone($0) }
        }
        return [.unknownItem, .zoneNotFound, .userDeletedZone].contains(ck.code)
    }

    /// Whether a failed accept may work later. The share being gone (`.unknownItem`, a
    /// deleted zone), or the link not this person's to use, never will. Pure.
    static func acceptFailureRetryable(_ error: Error) -> Bool {
        guard let ck = error as? CKError else { return false }
        if ck.code == .partialFailure, let inner = ck.partialErrorsByItemID?.values, !inner.isEmpty {
            return inner.allSatisfy { acceptFailureRetryable($0) }
        }
        switch ck.code {
        case .networkUnavailable, .networkFailure, .serviceUnavailable, .requestRateLimited, .zoneBusy,
             .accountTemporarilyUnavailable, .notAuthenticated, .operationCancelled, .serverResponseLost:
            return true
        default:
            return false
        }
    }

    // MARK: - Push local mutations up

    /// Fire-and-forget. No-ops silently if this timer has no CloudLink (pure local
    /// timer). `action` is a short human-readable verb ("paused", "resumed",
    /// "extended") written alongside this device's DisplayNameStore name for the "who
    /// did what" surfaces.
    ///
    /// Pushes of one timer run one at a time, in call order (N15): two started together
    /// (a Pause and a +5 min) used to race, and whichever save landed last won whole —
    /// sometimes the older one. Each push is planned against the timer's sync base (the
    /// server copy this device last saw, `SyncBase`): when the server moved since then,
    /// only what this device changed goes up, and a newer server change survives
    /// (`plannedPush`).
    static func pushUp(_ payload: TimerPayload, action: String, completion: @escaping () -> Void = {}) {
        reservePush(payload, action: action, completion: completion).open()
    }

    /// A push held back until `open()`/`send()`, reserved straight after the save that
    /// it carries. Paths that save, then await arming (seconds of AlarmKit work), then
    /// pushed left a gap in which the timer wasn't marked in flight: a pull landing
    /// there stored another phone's change over the save and moved the base to it,
    /// so the late push read that change as undone here and overwrote it for everyone
    /// (audit 2026-12-17, S1). Reserving takes the base and the in-flight mark at once,
    /// so a pull skips the timer (keeping its tokens) until the push has settled; the
    /// push itself still waits for the arming, so a conflict's re-arm to the server
    /// copy (`rearmAdopted`) comes after it, never before.
    ///
    /// Every reservation must be opened — pushes of the same timer queue behind it.
    /// Callers `defer { push.open() }` so a throw can't strand the queue.
    static func reservePush(_ payload: TimerPayload, action: String, completion: @escaping () -> Void = {}) -> ReservedPush {
        // Each person's own clock (owner's pick, 2026-12-19): moving a shared floating
        // celebration on to its next run stays on this phone. Pushed, the first person
        // past midnight moved everyone further west on before their own moment came.
        if staysOnThisPhone(payload, action: action, isShared: CloudLinkStore.get(timerID: payload.id)?.isShared == true) {
            CloudLinkStore.setLocalRun(timerID: payload.id, end: payload.endDate)
            let skipped = ReservedPush()
            skipped.finish()
            completion()
            return skipped
        }
        // The base goes with the snapshot: read now, not after the fetch. A pull landing
        // in between moves the stored base to another phone's change, and planning
        // against that would hide it — the stale push would overwrite it.
        // An Edit that moves the date is a new date for everyone, not this phone's run.
        if action == "edited", let mark = CloudLinkStore.localRunEnd(timerID: payload.id),
           editMovesLocalRun(payload, mark: mark, markZone: CloudLinkStore.localRunZone(timerID: payload.id) ?? .current) {
            CloudLinkStore.setLocalRun(timerID: payload.id, end: nil)
        }
        let calledAt = Date()
        let callBase = SyncBase.load(timerID: payload.id)
        let reserved = ReservedPush()
        // Owed from the start, settled when it lands: owed only after a failure, a push
        // cut off by the process ending (Siri, a Live Activity button, a swipe-away) was
        // never re-sent, and the next pull stored the server's copy over the change
        // (audit 2026-12-19, Y1).
        let linked = CloudLinkStore.get(timerID: payload.id) != nil
        if linked {
            unsettledPushes.withLock { $0[payload.id, default: 0] += 1 }
            CloudLinkStore.setPushOwed(timerID: payload.id, action: action)
        }
        pushQueue.run(payload.id) { done in
            reserved.whenOpened {
                let base = pushBase(callTimeBase: callBase, ownSave: ownSaves.withLock { $0[payload.id] }, calledAt: calledAt)
                performPush(payload, action: action, base: base) {
                    if linked { unsettledPushes.withLock { $0[payload.id, default: 1] -= 1; if $0[payload.id] ?? 0 <= 0 { $0[payload.id] = nil } } }
                    done()
                    completion()
                    reserved.finish()
                }
            }
        }
        return reserved
    }

    /// A pull leaves this timer's pulled copy unstored: a push of it is running, queued
    /// or reserved (this process), or in flight in another process (App Group mark).
    /// Or one settled after the pull began (`since`): the pull's copy predates its save.
    /// A participant's accept sets the base only when there is none for that record yet.
    static func acceptWritesBase(existing: CKRecord?, accepted: CKRecord) -> Bool {
        existing?.recordID != accepted.recordID
    }

    static func pullSkipsForPush(timerID: String, pullStarted since: Date? = nil) -> Bool {
        pushQueue.isBusy(timerID) || CloudLinkStore.isPushInFlight(timerID: timerID)
            || since.map { CloudLinkStore.pushSettled(timerID: timerID, since: $0) } == true
            || CloudLinkStore.owedPush(timerID: timerID) != nil
    }

    /// Whether a failed push should be owed and re-sent: the failure says nothing about
    /// the change itself (no network, iCloud busy or signed out for now, a conflict that
    /// lasted past the one re-plan). A refusal (view-only), a missing record or zone,
    /// or a malformed request would fail the same way again.
    static func pushFailureIsRetryable(_ error: Error) -> Bool {
        if let url = error as? URLError {
            return [.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotConnectToHost,
                    .cannotFindHost, .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff].contains(url.code)
        }
        guard let ck = error as? CKError else { return false }
        if ck.code == .partialFailure {
            let inner = ck.partialErrorsByItemID?.values ?? [:].values
            return !inner.isEmpty && inner.allSatisfy { pushFailureIsRetryable($0) || ($0 as? CKError)?.code == .batchRequestFailed }
        }
        switch ck.code {
        case .networkUnavailable, .networkFailure, .serviceUnavailable, .requestRateLimited, .zoneBusy,
             .accountTemporarilyUnavailable, .serverRecordChanged, .notAuthenticated, .operationCancelled, .serverResponseLost:
            return true
        case .quotaExceeded:
            // iCloud full: the change waits (owed, renewed by each retry) until space is freed,
            // instead of being dropped without a word (audit 2026-12-19, Y8).
            log("push refused: iCloud storage is full")
            return true
        default:
            return false
        }
    }

    /// Records the outcome of a push for the owed-push mark: owed after a passing
    /// failure, settled (cleared) otherwise.
    private static func notePushOutcome(_ timerID: String, pushed: TimerPayload, action: String, failure: Error?) {
        if let failure, pushFailureIsRetryable(failure) || ownerWriteRefused(failure, timerID: timerID) {
            CloudLinkStore.setPushOwed(timerID: timerID, action: action)
        } else if unsettledPushes.withLock({ ($0[timerID] ?? 0) > 1 }) {
            // A later reserved push of this timer hasn't landed: it stays owed.
        } else if keepsOwed(pushed: pushed, stored: TimerStore.loadAll().first { $0.id == timerID }) {
            // A newer change is stored than the one that landed — another process's
            // (Messages, an intent), whose own count this one can't see. It stays owed
            // until a push of it lands (cross-check Y1).
        } else {
            CloudLinkStore.setPushOwed(timerID: timerID, action: nil)
        }
    }

    /// Whether a push that landed leaves the timer owed: the stored copy has changed
    /// since what was sent. Pure.
    static func keepsOwed(pushed: TimerPayload, stored: TimerPayload?) -> Bool {
        guard let stored else { return false }
        return pushed.hasOutsideChange(stored)
    }

    /// Re-sends every owed push from the stored copy (the app, before each pull). Goes
    /// through the usual merge: a field only this phone changed goes up; one another
    /// phone also changed since goes to the newer stamp. Asks for another pull once a
    /// re-send settles, since the pull that ran meanwhile left the timer out.
    static func retryOwedPushes() {
        let owed = CloudLinkStore.owedPushes()
        guard !owed.isEmpty else { return }
        let stored = Dictionary(TimerStore.loadAll().map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let group = DispatchGroup()
        var retried: [String] = []
        for (id, action) in owed {
            // An upload owed while a share was joined meanwhile isn't this person's own
            // record to send: the share is (sync audit #6).
            if action == "added", CloudLinkStore.get(timerID: id)?.isOwner == false {
                CloudLinkStore.setPushOwed(timerID: id, action: nil)
                continue
            }
            // Removed with Undo still offered: kept owed, so an Undo brings the change back
            // with it (re-audit, sync #5).
            if stored[id] == nil, CloudLinkStore.isUndoPending(timerID: id) { continue }
            // An owed upload (`adoptOwnTimer`, made offline) has no link yet.
            guard let payload = stored[id], CloudLinkStore.get(timerID: id) != nil || (action == "added" && syncOwnTimers) else {
                CloudLinkStore.setPushOwed(timerID: id, action: nil)
                continue
            }
            guard !pushQueue.isBusy(id), !CloudLinkStore.isPushInFlight(timerID: id) else { continue }
            log("retrying owed push \(id) (\(action))")
            group.enter()
            retried.append(id)
            pushUp(payload, action: action) { group.leave() }
        }
        group.notify(queue: .main) {
            // Only when one went through: a re-send still failing (offline) would
            // otherwise ask for a pull that retries it again, in a loop.
            guard retried.contains(where: { CloudLinkStore.owedPush(timerID: $0) == nil }) else { return }
            NotificationCenter.default.post(name: pullRequested, object: nil)
        }
    }

    /// Actions that start a celebration's next run: Repeat, Next Year (the alert's, the
    /// card's, the moment's).
    static let nextRunActions: Set<String> = ["repeated", "advanced", "nextYear"]

    /// Reserved linked pushes per timer not yet settled (this process).
    private static let unsettledPushes = OSAllocatedUnfairLock<[String: Int]>(initialState: [:])

    static func staysOnThisPhone(_ payload: TimerPayload, action: String, isShared: Bool) -> Bool {
        isShared && payload.celebration?.floating == true && nextRunActions.contains(action)
    }

    /// Whether an Edit moved a locally made run's date: judged on the clock the run was
    /// made on, so a rename after travel (the run's instant re-projected into the new
    /// zone) isn't read as a new date for everyone. Pure.
    static func editMovesLocalRun(_ edited: TimerPayload, mark: Date, markZone: TimeZone) -> Bool {
        abs(edited.projectedCelebration(in: markZone).endDate.timeIntervalSince(mark)) >= 1
    }

    /// Shared, and this phone made a next run of it (`CloudLinkStore.setLocalRun`).
    static func keepsLocalRun(timerID: String) -> Bool {
        CloudLinkStore.get(timerID: timerID)?.isShared == true && CloudLinkStore.localRunEnd(timerID: timerID) != nil
    }

    /// Whether `local` is a floating celebration's next run made on this phone, past the
    /// shared copy's run (which is over here). Pure.
    static func isLocalNextRun(_ local: TimerPayload, of shared: TimerPayload, at date: Date) -> Bool {
        guard local.celebration?.floating == true, shared.celebration?.floating == true else { return false }
        let theirs = shared.advancedSequence(at: date), mine = local.advancedSequence(at: date)
        return theirs.endDate <= date && mine.endDate > theirs.endDate.addingTimeInterval(1)
    }

    /// A pulled copy of a shared floating celebration still on the run this phone moved
    /// on from: keeps this phone's run, takes the rest (name, toggles). Otherwise the
    /// pulled copy. Pure.
    static func keepingLocalRun(pulled: TimerPayload, stored: TimerPayload?, isShared: Bool, at date: Date) -> TimerPayload {
        guard isShared, let stored, isLocalNextRun(stored, of: pulled, at: date) else { return pulled }
        var merged = stored
        merged.label = pulled.label
        merged.alarmEnabled = pulled.alarmEnabled
        merged.vibrationEnabled = pulled.vibrationEnabled
        merged.updatedAt = [stored.updatedAt, pulled.updatedAt].compactMap { $0 }.max()
        return merged
    }

    final class ReservedPush: @unchecked Sendable {
        private let lock = NSLock()
        private var opened = false
        private var pending: (() -> Void)?
        private var finished = false
        private var waiters: [CheckedContinuation<Void, Never>] = []

        fileprivate func whenOpened(_ work: @escaping () -> Void) {
            lock.lock()
            guard opened else { pending = work; lock.unlock(); return }
            lock.unlock()
            work()
        }

        /// Lets the push go (once; later calls do nothing).
        func open() {
            lock.lock()
            guard !opened else { lock.unlock(); return }
            opened = true
            let work = pending
            pending = nil
            lock.unlock()
            work?()
        }

        fileprivate func finish() {
            lock.lock()
            finished = true
            let resumed = waiters
            waiters = []
            lock.unlock()
            resumed.forEach { $0.resume() }
        }

        /// Lets the push go and waits until it has settled (best-effort, as `pushUpAwaiting`).
        func send() async {
            open()
            await withCheckedContinuation { continuation in
                lock.lock()
                if finished { lock.unlock(); continuation.resume(); return }
                waiters.append(continuation)
                lock.unlock()
            }
        }

        /// Settled (tests).
        var isFinished: Bool { lock.lock(); defer { lock.unlock() }; return finished }
    }

    /// The last record this process's own push saved, per timer, and when. A push queued
    /// behind it was built on the stored copy that already held that change, so that
    /// record — not the base read at call time — is its ancestor.
    private static let ownSaves = OSAllocatedUnfairLock<[String: (record: CKRecord, at: Date)]>(initialState: [:])

    /// A saved record is the next queued push's ancestor only if it is exactly what this
    /// push sent — the server kept nothing of its own. If it kept another phone's change,
    /// the next snapshot (built from the stored copy, which doesn't have that change yet)
    /// would read as having undone it and overwrite it; that push uses its call-time
    /// base instead.
    static func ownSaveIsAncestor(pushed: TimerPayload, saved: CKRecord, at date: Date = Date()) -> Bool {
        guard let result = makePayload(from: saved) else { return false }
        return changedFields(from: pushed, to: result, at: date).isEmpty
    }

    private static func noteOwnSave(_ saved: CKRecord, pushed: TimerPayload) {
        let usable = ownSaveIsAncestor(pushed: pushed, saved: saved)
        ownSaves.withLock { $0[pushed.id] = usable ? (saved, Date()) : nil }
    }

    /// The ancestor for a push called at `calledAt`: this process's own save if it
    /// landed after the call (an earlier queued push), else the base read at call time.
    static func pushBase(callTimeBase: CKRecord?, ownSave: (record: CKRecord, at: Date)?, calledAt: Date) -> CKRecord? {
        if let ownSave, ownSave.at >= calledAt { return ownSave.record }
        return callTimeBase
    }

    private static func performPush(_ payload: TimerPayload, action: String, base: CKRecord?, completion: @escaping () -> Void) {
        guard let link = CloudLinkStore.get(timerID: payload.id) else {
            // Not in iCloud yet: with "Sync with iCloud" on, upload it as this person's own.
            return adoptOwnTimer(payload, completion: completion)
        }
        let scope: SyncScope = link.isOwner ? .owner : .participant
        let zoneID = CKRecordZone.ID(zoneName: link.zoneName, ownerName: link.zoneOwnerName)
        let recordID = CKRecord.ID(recordName: link.recordName, zoneID: zoneID)
        let database = scope.database

        database.fetch(withRecordID: recordID) { record, error in
            // Record vanished server-side (e.g. owner deleted it elsewhere) — a future
            // pullChanges reconciles this locally; nothing to push to here.
            guard let record else {
                if let error { log("pushUp(\(payload.id)) fetch failed: \(error)") }
                notePushOutcome(payload.id, pushed: payload, action: action, failure: error)
                completion()
                return
            }
            push(payload, action: action, server: record, base: base,
                 to: database, retryOnConflict: true, completion: completion)
        }
    }

    /// Per-timer FIFO for `pushUp`: the next push for an id starts when the previous
    /// one called back. Process-local; pushes from another process (Messages) still
    /// interleave, and the sync base covers those.
    /// Posted (Darwin, crosses processes) by the notification service after it stores
    /// pulled copies. The app turns it into `.externalTimerStoreChange`: while it sat in
    /// front, its list kept the old copy, and a tap pushed those values back as edits
    /// (the base the notification service wrote already described the new copy).
    static let storeChangedDarwinName = "com.lokesh.sharedTimer.storeChanged"

    /// A repeating countdown that rolled over takes `duration` = next end − the moment it
    /// was projected (`advancedRecurrence`), so two copies of one occurrence projected at
    /// different times differ there by nobody's change: a peek read an unchanged,
    /// rolled-over countdown as news (core F6). Its real changes show in the end date,
    /// the pause or the rule, so `duration` isn't compared for it.
    static func durationDiffers(_ a: TimerPayload, _ b: TimerPayload) -> Bool {
        if a.recurrence != nil, b.recurrence != nil { return false }
        return abs(a.duration - b.duration) >= 1
    }

    /// Whether a pulled copy says something the stored one doesn't (the notification
    /// service's "is this news" test): every field the record carries, because the pull
    /// also wrote the copy's sync base. Both sides projected to the same moment by the
    /// caller. CloudKit keeps dates to the millisecond, hence the 1 s tolerances. Pure;
    /// tested through a record round trip so an echo never reads as a change.
    static func pulledCopyDiffers(stored: TimerPayload, pulled: TimerPayload) -> Bool {
        // A floating celebration from another time zone is compared as read here.
        let old = stored.projectedCelebration(), new = pulled.projectedCelebration()
        func differs(_ a: Date?, _ b: Date?) -> Bool {
            switch (a, b) {
            case let (a?, b?): return abs(a.timeIntervalSince(b)) >= 1
            case (nil, nil): return false
            default: return true
            }
        }
        return differs(old.endDate, new.endDate) || differs(old.updatedAt, new.updatedAt)
            || old.isPaused != new.isPaused || old.label != new.label
            || old.alarmEnabled != new.alarmEnabled || old.vibrationEnabled != new.vibrationEnabled
            || old.kind != new.kind || durationDiffers(old, new)
            || abs((old.pausedRemaining ?? 0) - (new.pausedRemaining ?? 0)) >= 1
            || old.sequence?.phaseIndex != new.sequence?.phaseIndex || old.sequence?.loopIndex != new.sequence?.loopIndex
            || old.recurrence != new.recurrence || differs(old.scheduledStartDate, new.scheduledStartDate)
            || old.celebration != new.celebration
    }

    /// A copy a peek pulled that this phone must act on, and whether it may request a
    /// Live Activity card.
    struct PulledChange {
        let payload: TimerPayload
        /// New to this phone, or its finish moved (someone resumed, extended or repeated
        /// it). A rename or toggle only updates an existing card, so a card the person
        /// swiped away stays gone.
        let requestsCard: Bool
    }

    /// The pulled copies that differ from what this phone stored before the pull
    /// (`prior`, projected with `advancedSequence`), as the notification service filters
    /// them. Messages re-armed and re-requested a card for every pulled copy, unchanged
    /// ones too, which brought back cards people had swiped away, for timers other than
    /// the open one too (1.0.14 C5 #1).
    static func pulledChanges(_ updated: [TimerPayload], prior: [String: TimerPayload]) -> [PulledChange] {
        updated.compactMap { payload in
            guard let old = prior[payload.id] else { return PulledChange(payload: payload, requestsCard: true) }
            guard pulledCopyDiffers(stored: old, pulled: payload) else { return nil }
            return PulledChange(payload: payload, requestsCard: TimerStore.finishMoved(from: old, to: payload))
        }
    }

    static func postStoreChangedAcrossProcesses() {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             CFNotificationName(storeChangedDarwinName as CFString), nil, nil, true)
    }

    private static let pushQueue = PushQueue(onBusyChange: { CloudLinkStore.setPushInFlight(timerID: $0, $1) })


    final class PushQueue: @unchecked Sendable {
        private let lock = NSLock()
        private var waiting: [String: [(@escaping () -> Void) -> Void]] = [:]
        /// Told when a timer's queue starts (true) and empties (false) — the shared queue
        /// mirrors it into the App Group for other processes.
        private let onBusyChange: ((String, Bool) -> Void)?

        private let refreshEvery: TimeInterval

        init(refreshEvery: TimeInterval = 30, onBusyChange: ((String, Bool) -> Void)? = nil) {
            self.refreshEvery = refreshEvery
            self.onBusyChange = onBusyChange
        }

        /// A push for this id is running or waiting (this process only).
        func isBusy(_ id: String) -> Bool {
            lock.lock(); defer { lock.unlock() }
            return waiting[id] != nil
        }

        func run(_ id: String, _ work: @escaping (@escaping () -> Void) -> Void) {
            lock.lock()
            if waiting[id] != nil {
                waiting[id]!.append(work)
                lock.unlock()
                return
            }
            waiting[id] = []
            // Under the lock, so a queue emptying on another thread can't write its
            // "false" after this "true".
            onBusyChange?(id, true)
            if onBusyChange != nil { keepFresh(id) }
            lock.unlock()
            start(id, work)
        }

        /// The App Group mark lapses after `pushInFlightLifetime` (so a process that died
        /// mid-push doesn't hold others' pulls back). A queue can stay busy longer — a
        /// reserved push waits for arming, which can wait on the AlarmKit prompt — so the
        /// mark is written again every `refreshEvery` while it is. Caller holds the lock.
        private var refreshers: [String: DispatchSourceTimer] = [:]
        private func keepFresh(_ id: String) {
            let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
            timer.schedule(deadline: .now() + refreshEvery, repeating: refreshEvery)
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                self.lock.lock(); defer { self.lock.unlock() }
                // Checked under the lock: an emptied queue has written its "false".
                guard self.waiting[id] != nil, self.refreshers[id] === timer else { return }
                self.onBusyChange?(id, true)
            }
            refreshers[id]?.cancel()
            refreshers[id] = timer
            timer.resume()
        }

        private func start(_ id: String, _ work: @escaping (@escaping () -> Void) -> Void) {
            var finished = false
            work { [self] in
                lock.lock()
                // Exactly once, even if a path calls back twice.
                guard !finished else { lock.unlock(); return }
                finished = true
                guard var queue = waiting[id], !queue.isEmpty else {
                    waiting[id] = nil
                    refreshers.removeValue(forKey: id)?.cancel()
                    onBusyChange?(id, false)
                    lock.unlock()
                    return
                }
                let next = queue.removeFirst()
                waiting[id] = queue
                lock.unlock()
                start(id, next)
            }
        }
    }

    /// Intents must keep the process alive through the fetch/save (including a conflict
    /// retry). Network failure remains best-effort, like other local timer mutations.
    // MARK: - Sync your own timers (1.0.7, D12)

    private static let syncOwnTimersKey = "syncOwnTimers"

    /// "Sync with iCloud" in Settings (off by default): every timer, not only shared
    /// ones, gets a record in this person's private zone, so it follows them to their
    /// other devices signed in to the same iCloud account. Each device arms its own
    /// alarm, so each one rings. No share is created; the record lives in the person's
    /// own private database (privacy label unchanged).
    static var syncOwnTimers: Bool {
        get { UserDefaults(suiteName: appGroupID)?.bool(forKey: syncOwnTimersKey) ?? false }
        set { UserDefaults(suiteName: appGroupID)?.set(newValue, forKey: syncOwnTimersKey) }
    }

    /// Uploads a timer that has no CloudLink as an owner record without a share.
    /// What `adoptOwnTimer` does with this person's own record already in iCloud.
    enum ExistingRecordChoice: Equatable { case takeServer, pushLocal }

    /// The server's copy wins only when its stamp is newer (`shouldAdopt`). Otherwise
    /// the copy here goes up: an unlinked timer's push reaches `adoptOwnTimer` with the
    /// change just made (a Pause), which taking the server's copy would have undone.
    static func existingRecordChoice(local: TimerPayload, server: TimerPayload) -> ExistingRecordChoice {
        local.shouldAdopt(server) ? .takeServer : .pushLocal
    }

    /// `adoptOwnTimer` found this person's own record already in iCloud: link the timer
    /// to it, with the record as its base, and keep the newer copy (`existingRecordChoice`)
    /// — the server's is stored and open screens reload and re-arm (`revertedToServer`);
    /// this phone's goes up through the usual merge. Skipped when a link appeared
    /// meanwhile (an accept, a pull) or the timer is no longer stored.
    private static func linkExistingOwnRecord(_ timerID: String, recordID: CKRecord.ID) {
        let fetch = CKFetchRecordsOperation(recordIDs: [recordID])
        fetch.perRecordResultBlock = { _, result in
            guard case .success(let record) = result, let server = makePayload(from: record) else { return }
            guard CloudLinkStore.get(timerID: timerID) == nil, !CloudLinkStore.hasLeft(timerID: timerID), !CloudLinkStore.isAcceptInFlight(timerID: timerID),
                  let local = TimerStore.loadAll().first(where: { $0.id == timerID }) else { return }
            CloudLinkStore.set(CloudLink(timerID: timerID, recordName: recordID.recordName, zoneName: recordID.zoneID.zoneName,
                                         zoneOwnerName: recordID.zoneID.ownerName, isOwner: true,
                                         shareRecordName: record.share?.recordID.recordName))
            SyncBase.store(record, timerID: timerID)
            switch existingRecordChoice(local: local, server: server) {
            case .takeServer:
                CloudLinkStore.setPushOwed(timerID: timerID, action: nil)
                TimerStore.save(server)
                log("adoptOwnTimer(\(timerID)): linked the record already in iCloud, its copy is newer")
                DispatchQueue.main.async { NotificationCenter.default.post(name: revertedToServer, object: server) }
            case .pushLocal:
                log("adoptOwnTimer(\(timerID)): linked the record already in iCloud, pushing this copy")
                pushUp(local, action: "updated")
            }
        }
        container.privateCloudDatabase.add(fetch)
    }

    /// Whether iCloud can carry the timer whole. A sequence past the wire limits (only
    /// the 64 KiB envelope since the builder checks it; older ones may exist) is written
    /// without `sequenceData`, so every other device and person got one plain timer, and
    /// the server's copy came back over this phone's sequence (core F7 follow-up).
    static func canTravel(_ payload: TimerPayload) -> Bool {
        payload.linkCarriesWholeSequence
    }

    /// A server copy without the sequence this phone holds and can't send: never stored
    /// over it (pull, post-push settlement, refused-write revert). Nothing else turns a
    /// sequence into a plain timer remotely: Edit refuses sequences, Cancel keeps the
    /// sequence (exhausted), and older apps leave `sequenceData` as it is on the server.
    static func pulledCopyLosesSequence(stored: TimerPayload?, pulled: TimerPayload) -> Bool {
        guard let stored, pulled.sequence == nil, stored.sequence != nil else { return false }
        return !canTravel(stored)
    }

    static func adoptOwnTimer(_ payload: TimerPayload, completion: @escaping () -> Void = {}) {
        // Never from the unit/device test host: with "Sync with iCloud" on, test
        // fixtures pushed through the real action paths were uploaded and synced to the
        // owner's other devices.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil, syncOwnTimers, CloudLinkStore.get(timerID: payload.id) == nil,
              !CloudLinkStore.hasLeft(timerID: payload.id),
              !CloudLinkStore.isAcceptInFlight(timerID: payload.id),
              // Nor a copy still joining someone's share (a failed accept to retry):
              // uploaded as this person's own, the retry saw a link and never joined
              // (cross-check M6).
              // Nor one waiting on a join request: uploaded, the owner's let-in could
              // never be joined (sharing audit #1).
              !CloudLinkStore.isJoiningSomeoneElses(timerID: payload.id),
              // A push queued before a delete (here, or a remote one a pull applied) found
              // the link gone and re-created the deleted record for every device.
              !CloudLinkStore.pendingDeletes().contains(where: { $0.timerID == payload.id }),
              TimerStore.loadAll().contains(where: { $0.id == payload.id }),
              // Never uploaded flattened (see `canTravel`).
              canTravel(payload) else { return completion() }
        ensureZoneExists { ok in
            // Offline the zone check fails first: owed, so it goes up when iCloud is back
            // (Y7 — only a failed save was owed).
            guard ok else {
                CloudLinkStore.setPushOwed(timerID: payload.id, action: "added")
                return completion()
            }
            let zoneID = CKRecordZone.ID(zoneName: zoneName, ownerName: CKCurrentUserDefaultName)
            let record = CKRecord(recordType: recordType, recordID: CKRecord.ID(recordName: payload.id, zoneID: zoneID))
            applyFields(from: payload, to: record)
            // Owed from the start, as a linked push is from its reserve: an upload cut off
            // by the process ending (Messages closed, the app swiped away) was never sent
            // until the timer next changed (sync audit #6). Cleared once it lands or can't.
            CloudLinkStore.setPushOwed(timerID: payload.id, action: "added")
            let operation = CKModifyRecordsOperation(recordsToSave: [record], recordIDsToDelete: nil)
            operation.savePolicy = .ifServerRecordUnchanged
            operation.perRecordSaveBlock = { _, result in
                switch result {
                case .success(let saved):
                    // Re-checked: a share accepted for this id while the upload was in
                    // flight set a participant link, which must win — overwriting it pointed
                    // the timer at this person's private copy and cut it off from the share.
                    // The private copy just uploaded is removed again so this person's other
                    // devices don't take it in as a second, synced timer.
                    if let link = CloudLinkStore.get(timerID: payload.id) {
                        log("adoptOwnTimer(\(payload.id)): a link appeared meanwhile; keeping it")
                        CloudLinkStore.setPushOwed(timerID: payload.id, action: nil)
                        // Only a participant link means the upload is a stray copy. An owner
                        // link (a pull linked this very record) points at it — keep it.
                        if !link.isOwner { removeStrayUpload(payload.id) }
                        return
                    }
                    CloudLinkStore.setPushOwed(timerID: payload.id, action: nil)
                    // Deleted while it uploaded: linked, the next pull (or another device)
                    // brought it back. The upload is removed instead (audit Y5).
                    if !TimerStore.loadAll().contains(where: { $0.id == payload.id })
                        || CloudLinkStore.pendingDeletes().contains(where: { $0.timerID == payload.id }) {
                        log("adoptOwnTimer(\(payload.id)): deleted while uploading; removing the upload")
                        removeStrayUpload(payload.id)
                        return
                    }
                    SyncBase.storeIfDescribesStored(saved, timerID: payload.id)
                    CloudLinkStore.set(CloudLink(timerID: payload.id, recordName: payload.id, zoneName: zoneName,
                                                 zoneOwnerName: CKCurrentUserDefaultName, isOwner: true, shareRecordName: nil))
                case .failure(let error):
                    log("adoptOwnTimer(\(payload.id)) failed: \(error)")
                    // The record is already there (this person's other device uploaded it,
                    // or its link was lost here): saving a new one can never succeed, and
                    // the timer stayed unlinked for good. Link it to that record and take
                    // the server's copy, as a pull would have (audit sync F10). Fetched
                    // here, not by clearing tokens for a pull: a pull already running
                    // saved its tokens over the cleared ones, so nothing was refetched.
                    // Stays owed: if linking that record doesn't happen (a link appeared,
                    // its fetch failed), the change is re-sent later rather than dropped
                    // (sync audit #7); linked, the re-send is a normal push.
                    if (error as? CKError)?.code == .serverRecordChanged {
                        linkExistingOwnRecord(payload.id, recordID: record.recordID)
                    } else if !pushFailureIsRetryable(error) {
                        // Made offline stays owed, so it goes up when iCloud is back (Y7);
                        // a failure no retry fixes isn't.
                        CloudLinkStore.setPushOwed(timerID: payload.id, action: nil)
                    }
                }
            }
            operation.modifyRecordsResultBlock = { result in
                // A whole operation that failed (offline) may report no record at all.
                // Not "already there" (`.serverRecordChanged`, alone or inside a partial
                // failure): the per-record block links that record instead.
                if case .failure(let error) = result, !pushFailureIsRetryable(error), !isRecordAlreadyThere(error),
                   CloudLinkStore.get(timerID: payload.id) == nil {
                    CloudLinkStore.setPushOwed(timerID: payload.id, action: nil)
                }
                completion()
            }
            container.privateCloudDatabase.add(operation)
        }
    }

    /// Turning sync on also forgets the private database's change tokens, so the next
    /// pull fetches this person's own records again: while sync was off, pulls skipped
    /// the ones other devices uploaded (see `fetchZoneChanges`) and moved past them, so
    /// those timers never arrived until each changed again.
    static func refetchOwnRecords() {
        clearingTokensFromOutside {
            clearToken(key: "dbChangeToken.\(SyncScope.owner.rawValue)")
            // Every zone token, not only the private zone's: its key embeds the owner name
            // CloudKit reports, which hasn't been read back on a device. Shared zones are
            // simply refetched too (one larger pull; nothing is skipped).
            for key in storedTokenKeys() where key.hasPrefix("zoneChangeToken.") {
                clearToken(key: key)
            }
        }
        // Pull now (the list does it, so the results are armed like any pull) rather
        // than at the next foreground.
        DispatchQueue.main.async { NotificationCenter.default.post(name: pullRequested, object: nil) }
    }

    /// Asks the main app's list to pull now (`refetchOwnRecords`).
    static let pullRequested = Notification.Name("SharedTimerCloudPullRequested")

    /// Turning sync on uploads every timer that isn't in iCloud yet.
    static func adoptAllOwnTimers() {
        for payload in TimerStore.loadAll() where CloudLinkStore.get(timerID: payload.id) == nil {
            adoptOwnTimer(payload)
        }
    }

    // Turning sync off only stops adopting new timers: ones already synced keep their
    // links. Dropping them left records in iCloud that a later local delete never
    // removed, so the other devices kept showing timers deleted here.

    /// Adds a CKShare to an owner record that has none yet (a synced timer being shared).
    private static func shareExistingRecord(_ record: CKRecord, payload: TimerPayload, access: ShareAccess = .canChange, completion: @escaping (CKShare?) -> Void) {
        let share = CKShare(rootRecord: record)
        share.publicPermission = access.permission
        share[CKShare.SystemFieldKey.title] = payload.label as CKRecordValue
        let operation = CKModifyRecordsOperation(recordsToSave: [record, share], recordIDsToDelete: nil)
        operation.savePolicy = .changedKeys
        var url: URL?
        var savedShare: CKShare?
        operation.perRecordSaveBlock = { _, result in
            // Read the URL from the saved instance (see createShare).
            if case .success(let saved) = result, !(saved is CKShare) {
                SyncBase.storeIfDescribesStored(saved, timerID: payload.id)
            }
            if case .success(let saved) = result, let saved = saved as? CKShare {
                url = saved.url
                savedShare = saved
                CloudLinkStore.update(timerID: payload.id) { link in
                    CloudLink(timerID: link.timerID, recordName: link.recordName, zoneName: link.zoneName,
                              zoneOwnerName: link.zoneOwnerName, isOwner: true, shareRecordName: saved.recordID.recordName)
                }
                if let url { CloudLinkStore.setShareURL(url, timerID: payload.id) }
            }
        }
        operation.modifyRecordsResultBlock = { _ in
            completion(url == nil ? nil : savedShare)
            if url != nil { DispatchQueue.main.async { NotificationCenter.default.post(name: sharingChanged, object: payload.id) } }
        }
        container.privateCloudDatabase.add(operation)
    }

    static func pushUpAwaiting(_ payload: TimerPayload, action: String) async {
        await withCheckedContinuation { continuation in
            pushUp(payload, action: action) { continuation.resume() }
        }
    }

    #if DEBUG
    /// Conflicts that went through `merged` in this process — the two-device clash test
    /// reads it to tell a real merge from two saves that simply didn't overlap.
    static let conflictMerges = OSAllocatedUnfairLock(initialState: 0)
    #endif

    private static func push(_ payload: TimerPayload, action: String, server: CKRecord, base: CKRecord?,
                             to database: CKDatabase, retryOnConflict: Bool, completion: @escaping () -> Void) {
        let plan = plannedPush(local: payload, action: action, server: server, base: base,
                               keepsLocalRun: keepsLocalRun(timerID: payload.id))
        guard let outgoing = plan.record else {
            // Nothing this device changed since its base survives against the server's
            // newer copy: send nothing, and take that copy (store, base, alerts).
            notePushOutcome(payload.id, pushed: payload, action: action, failure: nil)
            return finish(adopted: settle(pushed: payload, serverNow: server), completion)
        }
        let operation = CKModifyRecordsOperation(recordsToSave: [outgoing], recordIDsToDelete: nil)
        // `.changedKeys` never compares change tags, so it never reported a conflict
        // and the merge below never ran — every push overwrote every field. pushUp
        // always saves a just-fetched record, so this only trips on a real race.
        operation.savePolicy = .ifServerRecordUnchanged
        var saved: CKRecord?
        operation.perRecordSaveBlock = { _, result in
            if case .success(let record) = result { saved = record }
        }
        operation.modifyRecordsResultBlock = { result in
            guard case .failure(let error) = result else {
                notePushOutcome(payload.id, pushed: payload, action: action, failure: nil)
                guard let saved else { return completion() }
                noteOwnSave(saved, pushed: payload)
                return finish(adopted: settle(pushed: payload, serverNow: saved), completion)
            }
            if isPermissionFailure(error, for: outgoing.recordID),
               refusedWriteMeansViewOnly(isOwner: CloudLinkStore.get(timerID: payload.id)?.isOwner) {
                // The owner made this share view-only since we last checked: CloudKit
                // refused the write. Stop offering changes here and put the server's
                // state back over the local edit — before `completion`, so an awaiting
                // caller (an intent) returns with the server's copy stored.
                notePushOutcome(payload.id, pushed: payload, action: action, failure: nil)
                revertToServer(outgoing.recordID, in: database, then: completion)
                return
            }
            guard retryOnConflict,
                  let conflict = serverRecordChangedError(from: error, for: outgoing.recordID),
                  let serverRecord = conflict.serverRecord else {
                log("pushUp save(\(outgoing.recordID.recordName)) failed: \(error)")
                notePushOutcome(payload.id, pushed: payload, action: action, failure: error)
                completion()
                return
            }
            #if DEBUG
            conflictMerges.withLock { $0 += 1 }
            #endif
            if let base {
                // Another write landed between the fetch and this save: plan again
                // against it, from the same base.
                push(payload, action: action, server: serverRecord, base: base, to: database, retryOnConflict: false, completion: completion)
            } else {
                // No base yet (a timer linked before N15): the fetched copy this push was
                // built on is the ancestor, as before.
                let merged = merged(client: outgoing, ancestor: conflict.ancestorRecord, server: serverRecord)
                saveMerged(merged, pushed: payload, action: action, to: database, completion: completion)
            }
        }
        database.add(operation)
    }

    private static func saveMerged(_ record: CKRecord, pushed: TimerPayload, action: String, to database: CKDatabase, completion: @escaping () -> Void) {
        let operation = CKModifyRecordsOperation(recordsToSave: [record], recordIDsToDelete: nil)
        operation.savePolicy = .ifServerRecordUnchanged
        var saved: CKRecord?
        operation.perRecordSaveBlock = { _, result in
            if case .success(let record) = result { saved = record }
        }
        operation.modifyRecordsResultBlock = { result in
            if case .failure(let error) = result {
                log("pushUp merged save(\(record.recordID.recordName)) failed: \(error)")
                notePushOutcome(pushed.id, pushed: pushed, action: action, failure: error)
            } else if let saved {
                notePushOutcome(pushed.id, pushed: pushed, action: action, failure: nil)
                // The merge may have kept the server's timing: follow it.
                noteOwnSave(saved, pushed: pushed)
                return finish(adopted: settle(pushed: pushed, serverNow: saved), completion)
            }
            completion()
        }
        database.add(operation)
    }

    // MARK: - Sync base (N15)

    /// What a push should send, given the server's current record and the copy this
    /// device last synced (`base`). `record` nil = send nothing; `settlement` then
    /// decides what this device takes from the server.
    struct PushPlan {
        let record: CKRecord?
    }

    /// The parts of a timer a person changes independently. `timing` is one state (end,
    /// pause, duration, start, phase position, repeat rule, kind) — never merged field by
    /// field (see `merged`).
    enum SyncField: CaseIterable {
        case timing, label, alarm, vibration

        var keys: [String] {
            switch self {
            case .timing: return Array(CloudSyncController.timingKeys) + ["kind"]
            case .label: return ["label"]
            case .alarm: return ["alarmEnabled"]
            case .vibration: return ["vibrationEnabled"]
            }
        }
    }

    /// What differs between two copies of one timer, both projected to the same moment
    /// (a sequence or repeating countdown moves on by the clock alone — that is no
    /// one's change) and with the 1 s tolerance used elsewhere (CloudKit keeps dates to
    /// the millisecond). Decoded values, never raw record bytes. A sequence's label and
    /// toggles are its current phase's projection, not editable, so only timing counts.
    static func changedFields(from old: TimerPayload, to new: TimerPayload, at date: Date) -> Set<SyncField> {
        let a = old.advancedSequence(at: date), b = new.advancedSequence(at: date)
        func differs(_ x: Date?, _ y: Date?) -> Bool {
            switch (x, y) {
            case let (x?, y?): return abs(x.timeIntervalSince(y)) >= 1
            case (nil, nil): return false
            default: return true
            }
        }
        var fields: Set<SyncField> = []
        let timing = differs(a.endDate, b.endDate) || a.isPaused != b.isPaused
            || abs((a.pausedRemaining ?? 0) - (b.pausedRemaining ?? 0)) >= 1
            || durationDiffers(a, b) || differs(a.scheduledStartDate, b.scheduledStartDate)
            || a.kind != b.kind || a.recurrence != b.recurrence || a.celebration != b.celebration
            || a.sequence?.phases != b.sequence?.phases || a.sequence?.loopCount != b.sequence?.loopCount
            || a.sequence?.phaseIndex != b.sequence?.phaseIndex || a.sequence?.loopIndex != b.sequence?.loopIndex
        if timing { fields.insert(.timing) }
        // A running sequence's label and toggles are its phase's (the phases carry them).
        // An ended one keeps its own: Cancel's silent snapshot turns both toggles off,
        // and without them the record kept them on, so everyone else's phone rang its
        // in-app alarm for a Cancel (audit 2026-12-19, Y4).
        func ended(_ p: TimerPayload) -> Bool { p.sequence.map { $0.loopIndex >= $0.loopCount } ?? false }
        if (a.sequence == nil && b.sequence == nil) || ended(a) || ended(b) {
            if a.label != b.label { fields.insert(.label) }
            if a.alarmEnabled != b.alarmEnabled { fields.insert(.alarm) }
            if a.vibrationEnabled != b.vibrationEnabled { fields.insert(.vibration) }
        }
        return fields
    }

    /// N15. Without a usable base (none yet, or one for another record — a stop and
    /// re-share makes a new record under the same timer id), every local field goes up,
    /// as before. Otherwise only the fields this device changed since its base are
    /// written onto the server's record; a field both sides changed goes to the newer
    /// `updatedAt` — the only place two phones' clocks are compared, and only for a true
    /// conflict. A push that would change nothing sends nothing (and no "Sam
    /// paused" for a pause that lost).
    /// `keepsLocalRun`: the timer is shared, so a floating celebration's next run made on
    /// this phone stays here (`staysOnThisPhone`) — never sent by a later change either.
    static func plannedPush(local: TimerPayload, action: String, server: CKRecord, base: CKRecord?, at date: Date = Date(),
                            keepsLocalRun: Bool = false) -> PushPlan {
        let localRun = keepsLocalRun && makePayload(from: server).map { isLocalNextRun(local, of: $0, at: date) } == true
        guard let base, base.recordID == server.recordID,
              let before = makePayload(from: base), let theirsNow = makePayload(from: server) else {
            let serverTiming = SyncField.timing.keys.map { ($0, server[$0]) }
            applyFields(from: local, to: server)
            // Everything but the run: a rename or a toggle still goes up.
            if localRun { for (key, value) in serverTiming { server[key] = value } }
            applyAttribution(action: action, to: server)
            return PushPlan(record: server)
        }
        var mine = changedFields(from: before, to: local, at: date)
        // A later run made on this phone left the record's timing behind on purpose: a
        // rename an hour after Next year in Tokyo moved New York on a year before its own
        // midnight (cross-check of K1).
        if localRun { mine.remove(.timing) }
        let theirs = changedFields(from: before, to: theirsNow, at: date)
        let localIsNewer = (local.updatedAt ?? .distantPast) > (theirsNow.updatedAt ?? .distantPast)
        // A field both sides changed since the base goes to the newer stamp (timing
        // included, as one group); a field only one side changed is that side's.
        let take = mine.filter { !theirs.contains($0) || localIsNewer }
        guard !take.isEmpty else { return PushPlan(record: nil) }

        let scratch = server.copy() as! CKRecord
        applyFields(from: local, to: scratch)
        for field in take {
            for key in field.keys {
                // A key neither copy has stays absent rather than being written as nil.
                if scratch[key] == nil, server[key] == nil { continue }
                server[key] = scratch[key]
            }
        }
        if let stamp = [local.updatedAt, theirsNow.updatedAt].compactMap({ $0 }).max() {
            server["updatedAt"] = stamp as CKRecordValue
        }
        // "Who did what" names this change only when all of it went up.
        if take == mine { applyAttribution(action: action, to: server) }
        return PushPlan(record: server)
    }

    /// What to do locally once the server holds `serverNow` after pushing `pushed`.
    /// The stored copy moved on since the snapshot was taken (a later tap, already
    /// queued to push): touch nothing — taking the server copy would erase that tap, and
    /// a base ahead of the stored copy makes old values look like edits. Otherwise the
    /// server copy becomes the base, and replaces the stored copy only if it differs.
    struct Settlement: Equatable {
        let storeBase: Bool
        let replaceStored: Bool
    }

    static func settlement(pushed: TimerPayload, stored: TimerPayload?, serverNow: TimerPayload?, at date: Date = Date(),
                           keepsLocalRun: Bool = false) -> Settlement {
        guard let stored, !pushed.hasOutsideChange(stored, at: date) else { return Settlement(storeBase: false, replaceStored: false) }
        if let serverNow, pulledCopyLosesSequence(stored: stored, pulled: serverNow) { return Settlement(storeBase: false, replaceStored: false) }
        guard let serverNow else { return Settlement(storeBase: true, replaceStored: false) }
        // The record's older run never replaces this phone's next run (the push left it
        // there on purpose); only its other fields would differ.
        let target = keepingLocalRun(pulled: serverNow, stored: stored, isShared: keepsLocalRun, at: date)
        return Settlement(storeBase: true, replaceStored: !changedFields(from: stored, to: target, at: date).isEmpty)
    }

    /// Applies `settlement`: the base, the stored copy, and — when the server's change
    /// won — open screens (they reload and re-arm, as for a refused write). Returns the
    /// copy that replaced the stored one, if any.
    private static func settle(pushed: TimerPayload, serverNow record: CKRecord) -> TimerPayload? {
        let stored = TimerStore.loadAll().first { $0.id == pushed.id }
        let server = makePayload(from: record)
        let shared = keepsLocalRun(timerID: pushed.id)
        let plan = settlement(pushed: pushed, stored: stored, serverNow: server, keepsLocalRun: shared)
        if plan.storeBase { SyncBase.store(record, timerID: pushed.id) }
        guard plan.replaceStored, let pulled = server else { return nil }
        let adopted = keepingLocalRun(pulled: pulled, stored: stored, isShared: shared, at: Date())
        // Only over the copy just read: removed or changed since (a Remove from My Timers,
        // a tap), it was saved back regardless (sync audit #9).
        guard TimerStore.save(adopted, ifStillMatching: stored?.advancedSequence()) else { return nil }
        DispatchQueue.main.async { NotificationCenter.default.post(name: revertedToServer, object: adopted) }
        return adopted
    }

    /// Set by the main app (AppDelegate): arms a timer whose stored copy a push just
    /// replaced with the server's, awaited — the push (and an intent's `perform()`
    /// awaiting it) returns only after the alarm matches the store. Without it a stale
    /// Lock Screen/Siri/Watch Pause that lost left the store running and the AlarmKit
    /// alarm paused (never rings). nil in extensions: Messages follows
    /// `revertedToServer`; the notification service doesn't push.
    nonisolated(unsafe) static var rearmAdopted: (@Sendable (TimerPayload) async -> Void)?

    static func finish(adopted: TimerPayload?, _ completion: @escaping () -> Void) {
        guard let adopted, let rearm = rearmAdopted else { return completion() }
        Task {
            await rearm(adopted)
            completion()
        }
    }

    /// The server record this device last synced for each timer (pulled, pushed,
    /// created, accepted): the ancestor `plannedPush` compares against. One archived
    /// CKRecord per timer in the App Group container, so the app, Messages and the
    /// notification service share it. Written wherever the stored copy is updated from
    /// the server — a base ahead of the stored copy would make old local values look
    /// like this device's edits. On device only; no CloudKit field.
    enum SyncBase {
        private static var directory: URL? {
            FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID)?
                .appendingPathComponent("SyncBase", isDirectory: true)
        }

        private static func url(_ timerID: String) -> URL? {
            let name = timerID.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? timerID
            return directory?.appendingPathComponent(name).appendingPathExtension("ckrecord")
        }

        static func load(timerID: String) -> CKRecord? {
            guard let url = url(timerID), let data = try? Data(contentsOf: url) else { return nil }
            return try? NSKeyedUnarchiver.unarchivedObject(ofClass: CKRecord.self, from: data)
        }

        static func store(_ record: CKRecord, timerID: String) {
            guard let directory, let url = url(timerID),
                  let data = try? NSKeyedArchiver.archivedData(withRootObject: record, requiringSecureCoding: true) else { return }
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }

        static func remove(timerID: String) {
            guard let url = url(timerID) else { return }
            try? FileManager.default.removeItem(at: url)
        }

        /// For a record this device saved itself (an upload, a share added to a record):
        /// the base only when it describes the stored copy (audit 2026-12-17, sync F5). A
        /// record saved from a copy that has since changed here, or an existing server
        /// record newer than the stored copy, made the next tap push the difference as
        /// this phone's own edit, undoing the newer change. Otherwise the old base stays.
        @discardableResult
        static func storeIfDescribesStored(_ record: CKRecord, timerID: String, at date: Date = Date()) -> Bool {
            guard let stored = TimerStore.loadAll().first(where: { $0.id == timerID }),
                  let saved = makePayload(from: record),
                  changedFields(from: saved, to: stored.advancedSequence(at: date), at: date).isEmpty else { return false }
            store(record, timerID: timerID)
            return true
        }
    }

    /// Three-way merge for a write conflict: only the keys this device changed since
    /// its fetch (`ancestor`) go onto the server's newer record, so a concurrent change
    /// to another field (their rename, our pause) survives. A key cleared to nil counts
    /// as changed. Without an ancestor every local key wins, as before.
    ///
    /// The timing keys are one state, not independent fields: `paused()` derives
    /// `pausedRemaining` from `endDate`, `resumed()` rewrites `endDate` and clears it. If
    /// this device changed any of them, all of them go together — merging them one by one
    /// produced states nobody made (a Resume racing its own Pause landed as "paused" for
    /// everyone, because only `endDate` differed from the pre-pause ancestor). And when
    /// the server's `updatedAt` is newer than this push's, the server's timing wins.
    static let timingKeys: Set<String> = ["endDate", "pausedRemaining", "duration", "scheduledStartDate",
                                          "sequenceData", "recurrenceData", "repeatRuleData", "celebrationData"]

    static func merged(client: CKRecord, ancestor: CKRecord?, server: CKRecord) -> CKRecord {
        let keys = Set(client.allKeys()).union(client.changedKeys()).union(ancestor?.allKeys() ?? []).union(timingKeys)
        func changed(_ key: String) -> Bool {
            guard let ancestor else { return true }
            return client[key] as? NSObject != ancestor[key] as? NSObject
        }
        // The server already holds a newer user change (`updatedAt` is stamped by every
        // pause/resume/extend/edit): its timing state and stamp stay. Without this the
        // order of two racing saves decided the outcome — a Pause landing after its own
        // Resume put the timer back to paused for everyone.
        let serverIsNewer: Bool = {
            guard let mine = client["updatedAt"] as? Date, let theirs = server["updatedAt"] as? Date else { return false }
            return theirs > mine
        }()
        let timingChanged = !serverIsNewer && timingKeys.contains(where: changed)
        for key in keys {
            // …and so does its "who did what": the banner must name the change that won.
            if serverIsNewer && (key == "updatedAt" || key == "lastActorName" || key == "lastAction") { continue }
            let isTiming = timingKeys.contains(key)
            guard isTiming ? timingChanged : changed(key) else { continue }
            // A timing key neither copy ever had stays absent rather than being written as nil.
            if isTiming, client[key] == nil, server[key] == nil { continue }
            server[key] = client[key]
        }
        return server
    }

    private static func isPermissionFailure(_ error: Error, for recordID: CKRecord.ID) -> Bool {
        guard let ckError = error as? CKError else { return false }
        if ckError.code == .permissionFailure { return true }
        return ckError.code == .partialFailure
            && (ckError.partialErrorsByItemID?[recordID] as? CKError)?.code == .permissionFailure
    }

    /// Posted on main with the server's copy (`object`) after the local copy was replaced
    /// by it — a refused write undone, or a push whose change lost to a newer one on the
    /// server (N15). The visible list/detail reload and re-arm from it.
    static let revertedToServer = Notification.Name("SharedTimerRevertedToServer")
    /// The owner refused this phone's change (it's view only now): the stored copy is the
    /// owner's again. Object: that copy.
    static let changeRefused = Notification.Name("SharedTimerChangeRefused")

    /// A write refused for permission makes a timer view-only only for someone it was
    /// shared with. The owner can always write their own record, and nothing would ever
    /// clear the mark for them (`refreshPermissions` reads participants only): such a
    /// refusal is kept as an owed push, like any other failure.
    static func refusedWriteMeansViewOnly(isOwner: Bool?) -> Bool {
        isOwner == false
    }

    /// The owner's own write refused for permission: owed, as the comment above says
    /// (it was dropped; audit Y12).
    static func ownerWriteRefused(_ error: Error, timerID: String) -> Bool {
        guard CloudLinkStore.get(timerID: timerID)?.isOwner == true, let ck = error as? CKError else { return false }
        if ck.code == .permissionFailure { return true }
        return ck.code == .partialFailure && (ck.partialErrorsByItemID?.values.contains { ($0 as? CKError)?.code == .permissionFailure } ?? false)
    }

    /// How long a refused push waits for the server copy before it completes anyway (the
    /// revert still lands when the fetch answers). The push queue, the in-flight mark and
    /// an awaiting intent all wait on that completion.
    static let revertWait: TimeInterval = 8

    private static func revertToServer(_ recordID: CKRecord.ID, in database: CKDatabase, then finished: @escaping () -> Void = {}) {
        let done = OSAllocatedUnfairLock(initialState: false)
        let completion = { if done.withLock({ let first = !$0; $0 = true; return first }) { finished() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + revertWait, execute: completion)
        guard let link = CloudLinkStore.all().values.first(where: { $0.recordName == recordID.recordName }) else { return completion() }
        TimerStore.setReadOnly(id: link.timerID, true)
        database.fetch(withRecordID: recordID) { record, _ in
            guard let record, let payload = makePayload(from: record) else {
                // Couldn't read the server copy now. A refused write changed nothing on
                // the server, so the database won't report this zone again on its own:
                // forget both tokens, and the next pull refetches every record.
                clearingTokensFromOutside {
                    clearToken(key: zoneTokenKey(recordID.zoneID))
                    clearToken(key: "dbChangeToken.\(link.isOwner ? SyncScope.owner.rawValue : SyncScope.participant.rawValue)")
                }
                DispatchQueue.main.async { NotificationCenter.default.post(name: permissionsChanged, object: [link.timerID]) }
                return completion()
            }
            if pulledCopyLosesSequence(stored: TimerStore.loadAll().first(where: { $0.id == link.timerID }), pulled: payload) {
                return completion()
            }
            DispatchQueue.main.async {
                // Removed meanwhile (Remove from My Timers before the refusal came back):
                // saving it brought the timer back, unlinked (sync audit #9).
                guard TimerStore.loadAll().contains(where: { $0.id == link.timerID }),
                      CloudLinkStore.get(timerID: link.timerID) != nil else { return completion() }
                SyncBase.store(record, timerID: link.timerID)
                // Store the server copy first, so the re-arm the permission change
                // triggers works from it, never from the refused edit.
                TimerStore.save(payload)
                NotificationCenter.default.post(name: revertedToServer, object: payload)
                NotificationCenter.default.post(name: permissionsChanged, object: [link.timerID])
                // Said, not only snapped back: a pause that silently undid itself looked
                // like a bug (deeper audit P8).
                NotificationCenter.default.post(name: changeRefused, object: payload)
                // After the server copy is stored: an awaiting caller returns with it.
                completion()
            }
        }
    }

    /// Posted on main after a participant permission changed (zone changes, the
    /// explicit refresh, a refused write); `object` is the `[String]` of timer ids that
    /// changed. Screens re-read `TimerStore.isReadOnly`; the app re-arms just those.
    static let permissionsChanged = Notification.Name("SharedTimerPermissionsChanged")

    /// Posted on main when a timer became shared or stopped being shared on this phone
    /// (`object`: its id) — the Manage Sharing button and remove wording follow it, and
    /// the app re-arms it (a timer that left a view-only share gets its buttons back).
    static let sharingChanged = Notification.Name("SharedTimerSharingChanged")

    /// Called (on CloudKit's queue) when a pull sees a change to one of this person's own
    /// shares. The app and Messages install `ShareInvites.ownerShareChanged`; nil in the
    /// notification service, which must not act on a peek.
    nonisolated(unsafe) static var ownerShareChanged: ((CKShare) -> Void)?

    /// Whether this person stopped waiting to be let into this timer's share (the app
    /// installs `ShareInvites.PendingRequests`). A pull that finds them let in afterwards
    /// hides it on this phone instead of adding it: Stop Waiting didn't stop the timer
    /// arriving (deeper audit P3). Hidden, never left: the account may have joined on
    /// purpose on another device. Nil elsewhere (Messages and the service leave this to
    /// the app's pull).
    nonisolated(unsafe) static var declinesJoin: ((String) -> Bool)?

    // MARK: People asking to join (per-person shares)

    struct AccessRequestAnnouncement: Equatable, Codable {
        let timerID: String
        let label: String
        let requesterID: String
        let name: String?
    }

    private static let announcementLock = AppGroupLock("HeardAccessRequests")
    /// Heard but not announced yet. In the App Group, not in memory: a pull saves its
    /// change token, so a request heard by a process that ended before announcing it (a
    /// background wake, the notification service, a quick launch) was never seen again —
    /// two of three requests were lost that way on device (2026-12-10).
    private static let heardRequestsKey = "heardAccessRequests.v1"
    private static var heardRequests: [AccessRequestAnnouncement] {
        get {
            guard let data = ShareInviteMemoryStore.defaults?.data(forKey: heardRequestsKey) else { return [] }
            return (try? JSONDecoder().decode([AccessRequestAnnouncement].self, from: data)) ?? []
        }
        set {
            if newValue.isEmpty { ShareInviteMemoryStore.defaults?.removeObject(forKey: heardRequestsKey) }
            else if let data = try? JSONEncoder().encode(newValue) { ShareInviteMemoryStore.defaults?.set(data, forKey: heardRequestsKey) }
        }
    }

    static func accessRequesterID(_ requester: CKShare.AccessRequester) -> String {
        let info = requester.participantLookupInfo
        return info.userRecordID?.recordName ?? info.emailAddress ?? info.phoneNumber ?? requester.userIdentity.userRecordID?.recordName ?? ""
    }

    /// Notes people asking to join one of this person's shares who weren't announced yet
    /// (any pull, a peek included: announcing consumes no change token).
    static func collectAccessRequests(_ share: CKShare) {
        guard share.publicPermission == .none, !share.requesters.isEmpty,
              let link = CloudLinkStore.all().values.first(where: { $0.isOwner && $0.shareRecordName == share.recordID.recordName })
        else { return }
        let label = TimerStore.loadAll().first { $0.id == link.timerID }?.label ?? (share[CKShare.SystemFieldKey.title] as? String) ?? ""
        // Already announced ones are skipped by `rememberHeard`, under its lock: read here,
        // outside it, an announcement in between let the same request be heard again.
        let heard = share.requesters.compactMap { requester -> AccessRequestAnnouncement? in
            let id = accessRequesterID(requester)
            guard !id.isEmpty else { return nil }
            let name = requester.userIdentity.nameComponents
                .map { PersonNameComponentsFormatter.localizedString(from: $0, style: .short) }
                .flatMap { $0.isEmpty ? nil : $0 }
            return AccessRequestAnnouncement(timerID: link.timerID, label: label, requesterID: id, name: name)
        }
        rememberHeard(heard)
    }

    /// Adds requests to the persisted not-yet-announced list, once per person and share,
    /// skipping any already announced (checked under the same lock `take…` marks them in).
    static func rememberHeard(_ heard: [AccessRequestAnnouncement]) {
        guard !heard.isEmpty else { return }
        announcementLock.withLock {
            var all = heardRequests
            for item in heard where !all.contains(where: { $0.timerID == item.timerID && $0.requesterID == item.requesterID })
                && !ShareInviteMemoryStore.get(item.timerID).announced.contains(item.requesterID) {
                all.append(item)
            }
            heardRequests = all
        }
    }

    /// Requests to join heard by pulls and not announced yet, at most `limit`; each one
    /// returned is marked announced (one alert per person and share). Marked before the
    /// lock is released, so a pull collecting meanwhile can't hear it again; and claimed
    /// across processes (`AccessRequestClaims`), since the app and the notification service
    /// are woken by the same push and each has only its own lock.
    static func takeAccessRequestAnnouncements(limit: Int = .max) -> [AccessRequestAnnouncement] {
        announcementLock.withLock {
            var all = heardRequests
            var taken: [AccessRequestAnnouncement] = []
            while taken.count < limit, !all.isEmpty {
                let item = all.removeFirst()
                // Already announced (by another process), or being announced by one right
                // now: dropped here, and not marked announced by this one.
                guard !ShareInviteMemoryStore.get(item.timerID).announced.contains(item.requesterID),
                      AccessRequestClaims.claim(timerID: item.timerID, requesterID: item.requesterID) else { continue }
                taken.append(item)
            }
            heardRequests = all
            for item in taken {
                ShareInviteMemoryStore.update(item.timerID) { memory in
                    if !memory.announced.contains(item.requesterID) { memory.announced.append(item.requesterID) }
                }
            }
            return taken
        }
    }

    /// Forgets requests heard for a timer and not announced yet (all of them for nil):
    /// it stopped being shared, left this phone or the iCloud account changed, so an
    /// alert would offer answers that can only fail.
    static func forgetHeardRequests(timerID: String?) {
        announcementLock.withLock {
            let all = heardRequests
            let kept = timerID.map { id in all.filter { $0.timerID != id } } ?? []
            if kept.count != all.count { heardRequests = kept }
        }
    }

    /// Who is announcing a request right now, across the app, Messages and the
    /// notification service: a file in the App Group, locked with `flock` (an `NSLock`
    /// only covers one process, and one process may not see another's UserDefaults write
    /// at once). A claim lasts `lifetime`, long enough for processes woken by the same
    /// push; `announced` in the invite memory is what keeps it to one alert after that.
    enum AccessRequestClaims {
        nonisolated(unsafe) static var directory: URL? =
            FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.lokesh.sharedTimer")
        static let lifetime: TimeInterval = 60

        /// True for the first caller per request within `lifetime`. Without the App Group
        /// folder (it always exists in a signed build) everyone may announce.
        static func claim(timerID: String, requesterID: String, now: Date = Date()) -> Bool {
            guard let directory else { return true }
            let fd = open(directory.appendingPathComponent("accessRequestClaims.lock").path, O_CREAT | O_RDWR, 0o600)
            guard fd >= 0 else { return true }
            defer { close(fd) }
            guard flock(fd, LOCK_EX) == 0 else { return true }
            defer { flock(fd, LOCK_UN) }
            let file = directory.appendingPathComponent("accessRequestClaims.json")
            let time = now.timeIntervalSince1970
            var claims = ((try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: Double].self, from: $0) } ?? [:])
                .filter { $0.value > time - lifetime && $0.value <= time + lifetime }
            let key = timerID + "\n" + requesterID
            guard claims[key] == nil else { return false }
            claims[key] = time
            if let data = try? JSONEncoder().encode(claims) { try? data.write(to: file, options: .atomic) }
            return true
        }
    }

    static func applyPermission(_ permission: CKShare.ParticipantPermission, shareRecordName: String) {
        let readOnly = permission == .readOnly
        let links = CloudLinkStore.all().values.filter { !$0.isOwner && $0.shareRecordName == shareRecordName }
        var changed: [String] = []
        for link in links where TimerStore.isReadOnly(id: link.timerID) != readOnly {
            TimerStore.setReadOnly(id: link.timerID, readOnly)
            changed.append(link.timerID)
        }
        if !changed.isEmpty {
            DispatchQueue.main.async { NotificationCenter.default.post(name: permissionsChanged, object: changed) }
        }
    }

    // MARK: Pull decisions (pure, unit-tested)

    /// The owner link after pulling a private-zone record whose share is `shareName`:
    /// a new or different share replaces the stored one (shared, or re-shared, on
    /// another device); nil = leave it. Never clears it — "no share" is only trusted
    /// once the server confirms (`dropShareIfGone`), since a pull can overlap this
    /// device's own share creation.
    static func ownerLink(_ link: CloudLink?, afterPullingShare shareName: String?) -> CloudLink? {
        guard let link, link.isOwner, let shareName, link.shareRecordName != shareName else { return nil }
        return CloudLink(timerID: link.timerID, recordName: link.recordName, zoneName: link.zoneName,
                         zoneOwnerName: link.zoneOwnerName, isOwner: true, shareRecordName: shareName)
    }

    /// The link for a shared-database record this device has no link for (joined on
    /// another device of the same iCloud account).
    static func participantLink(timerID: String, recordID: CKRecord.ID, shareRecordName: String?) -> CloudLink {
        CloudLink(timerID: timerID, recordName: recordID.recordName, zoneName: recordID.zoneID.zoneName,
                  zoneOwnerName: recordID.zoneID.ownerName, isOwner: false, shareRecordName: shareRecordName)
    }

    /// A private-zone record for a timer this device joined as a participant is a
    /// stray copy (an `adoptOwnTimer` upload that raced the accept) — ignore it.
    static func ignoresPrivateZoneChange(link: CloudLink?) -> Bool {
        link?.isOwner == false
    }

    /// A shared-zone record (or deletion) for a timer this phone follows elsewhere: its own
    /// record (owner link), or a participant link to another owner's zone. Copies keep the
    /// original id, so a share of someone's copy carries the same id. Pure.
    static func ignoresSharedZoneChange(link: CloudLink?, zoneID: CKRecordZone.ID) -> Bool {
        guard let link else { return false }
        return link.isOwner || link.zoneName != zoneID.zoneName || link.zoneOwnerName != zoneID.ownerName
    }

    /// Whether a deleted zone held this link. In this person's own database the zone is
    /// theirs whatever owner name it carries: CloudKit may write it as `__defaultOwner__`
    /// or as the account's record name, and an exact match let a purged zone keep its
    /// links (sync audit #12). A shared zone matches its owner exactly. Pure.
    static func zone(_ zoneID: CKRecordZone.ID, holds link: CloudLink, isPrivate: Bool) -> Bool {
        guard zoneID.zoneName == link.zoneName else { return false }
        return isPrivate ? link.isOwner : (!link.isOwner && link.zoneOwnerName == zoneID.ownerName)
    }

    /// A private-zone deletion applies only to a timer this device owns a link for:
    /// with Sync off another device's deletion of its own copy must not delete this
    /// device's timer, and a participant's stray-copy cleanup must not remove the share.
    static func appliesPrivateZoneDeletion(link: CloudLink?) -> Bool {
        link?.isOwner == true
    }

    /// A zone fetched from scratch (no token: expired, cleared, or a first pull) lists
    /// what exists and reports no deletions, so a timer deleted elsewhere before it
    /// stayed here for good (audit 2026-12-17, sync F7). The links this phone holds in
    /// that zone whose record didn't come back; each is then fetched directly
    /// (`recordsProvenGone`). Private database: own links by zone name (CloudKit may
    /// name the owner either way there). Shared: that owner's zone, by record name.
    static func linksMissingAfterRefetch(_ links: [CloudLink], zoneID: CKRecordZone.ID, isPrivate: Bool, seen: Set<String>) -> [CloudLink] {
        links.filter { link in
            guard link.zoneName == zoneID.zoneName, !seen.contains(link.recordName) else { return false }
            return isPrivate ? appliesPrivateZoneDeletion(link: link) : (!link.isOwner && link.zoneOwnerName == zoneID.ownerName)
        }
    }

    /// The records a direct fetch proved missing. Only "no such record" proves it; any
    /// other failure (offline, busy, no permission) says nothing and keeps the timer.
    static func recordsProvenGone(_ results: [CKRecord.ID: Result<CKRecord, Error>]) -> [CKRecord.ID] {
        results.compactMap { id, result in
            if case .failure(let error) = result, (error as? CKError)?.code == .unknownItem { return id }
            return nil
        }
    }

    /// Fetches `links`' records and returns the timer ids proven gone (`.unknownItem`).
    private static func confirmGone(_ links: [CloudLink], in zoneID: CKRecordZone.ID, database: CKDatabase, completion: @escaping ([String]) -> Void) {
        let byRecord = Dictionary(links.map { (CKRecord.ID(recordName: $0.recordName, zoneID: zoneID), $0.timerID) }, uniquingKeysWith: { first, _ in first })
        guard !byRecord.isEmpty else { return completion([]) }
        let operation = CKFetchRecordsOperation(recordIDs: Array(byRecord.keys))
        var results: [CKRecord.ID: Result<CKRecord, Error>] = [:]
        let lock = NSLock()
        operation.perRecordResultBlock = { id, result in
            lock.lock(); results[id] = result; lock.unlock()
        }
        operation.fetchRecordsResultBlock = { _ in
            lock.lock(); let all = results; lock.unlock()
            let gone = recordsProvenGone(all).compactMap { byRecord[$0] }
            if !gone.isEmpty { log("refetch from scratch: \(gone.count) linked record(s) gone: \(gone)") }
            completion(gone)
        }
        database.add(operation)
    }

    /// An owner link says shared, but the share may have been removed elsewhere (Stop
    /// Sharing on another of this person's devices). Downgrades only when the server
    /// reports the share record itself missing (`.unknownItem`) — every share path stores
    /// `shareRecordName` only after the server saved the share, so that's proof — and only
    /// if the link still names that share. A wrong downgrade would bring back a plain,
    /// unconfirmed Delete that removes the record for every participant.
    private static func dropShareIfGone(timerID: String, shareRecordName: String, zoneID: CKRecordZone.ID) {
        let database = container.privateCloudDatabase
        database.fetch(withRecordID: CKRecord.ID(recordName: shareRecordName, zoneID: zoneID)) { _, error in
            guard (error as? CKError)?.code == .unknownItem, let link = CloudLinkStore.get(timerID: timerID) else { return }
            // That share is gone — but the timer may have been shared again since
            // (stopped and re-shared on another device). Read the root record's current
            // share and adopt it; only a root with no share means "synced only".
            database.fetch(withRecordID: CKRecord.ID(recordName: link.recordName, zoneID: zoneID)) { root, rootError in
                guard rootError == nil, let root else { return }
                let current = root.share?.recordID.recordName
                var changed = false
                CloudLinkStore.update(timerID: timerID) { link in
                    guard link.isOwner, link.shareRecordName == shareRecordName else { return link }
                    changed = true
                    return CloudLink(timerID: link.timerID, recordName: link.recordName, zoneName: link.zoneName,
                                     zoneOwnerName: link.zoneOwnerName, isOwner: true, shareRecordName: current)
                }
                guard changed else { return }
                log("dropShareIfGone(\(timerID)): share \(shareRecordName) removed elsewhere; now \(current ?? "synced only")")
                CloudLinkStore.setShareURL(nil, timerID: timerID)
                DispatchQueue.main.async { NotificationCenter.default.post(name: sharingChanged, object: timerID) }
            }
        }
    }

    /// Re-reads whether this device may change each timer shared with it — the owner can
    /// switch a share between "view only" and "can make changes" at any time in Manage
    /// Sharing. Participant links only; the owner can always write. Calls back on main.
    static func refreshPermissions(for timerIDs: [String]? = nil, completion: @escaping () -> Void = {}) {
        // The full foreground pass also confirms owned shares still exist: a share
        // removed on another device may never surface as a changed record in a pull.
        if timerIDs == nil {
            for link in CloudLinkStore.all().values where link.isOwner {
                guard let shareName = link.shareRecordName else { continue }
                dropShareIfGone(timerID: link.timerID, shareRecordName: shareName,
                                zoneID: CKRecordZone.ID(zoneName: link.zoneName, ownerName: link.zoneOwnerName))
            }
        }
        let links = CloudLinkStore.all().values.filter { !$0.isOwner && (timerIDs?.contains($0.timerID) ?? true) }
        guard !links.isEmpty else { return DispatchQueue.main.async(execute: completion) }
        let group = DispatchGroup()
        for link in links {
            group.enter()
            let zoneID = CKRecordZone.ID(zoneName: link.zoneName, ownerName: link.zoneOwnerName)
            let database = SyncScope.participant.database
            database.fetch(withRecordID: CKRecord.ID(recordName: link.recordName, zoneID: zoneID)) { record, _ in
                guard let shareID = record?.share?.recordID else { return group.leave() }
                // Links from before participants stored this get it now, so later
                // permission changes in zone changes can find their timer.
                if link.shareRecordName == nil {
                    CloudLinkStore.update(timerID: link.timerID) { current in
                        CloudLink(timerID: current.timerID, recordName: current.recordName, zoneName: current.zoneName,
                                  zoneOwnerName: current.zoneOwnerName, isOwner: current.isOwner,
                                  shareRecordName: current.shareRecordName ?? shareID.recordName)
                    }
                }
                database.fetch(withRecordID: shareID) { share, _ in
                    if let permission = (share as? CKShare)?.currentUserParticipant?.permission {
                        applyPermission(permission, shareRecordName: shareID.recordName)
                    }
                    if let share = share as? CKShare { rememberOwnerName(of: share, timerID: link.timerID) }
                    group.leave()
                }
            }
        }
        group.notify(queue: .main, execute: completion)
    }

    /// The Shared tab's "From Sam", for a timer shared with this person. Only while it
    /// is still linked: a removal that ran meanwhile cleared it on purpose.
    static func rememberOwnerName(_ name: String?, timerID: String) {
        guard let name, CloudLinkStore.get(timerID: timerID).map({ !$0.isOwner }) == true else { return }
        ShareInviteMemoryStore.update(timerID) { if $0.ownerName != name { $0.ownerName = name } }
    }

    private static func rememberOwnerName(of share: CKShare, timerID: String) {
        let name = share.owner.userIdentity.nameComponents
            .map { PersonNameComponentsFormatter.localizedString(from: $0, style: .short) }
            .flatMap { $0.isEmpty ? nil : $0 }
        rememberOwnerName(name, timerID: timerID)
    }

    private static func serverRecordChangedError(from error: Error, for recordID: CKRecord.ID) -> CKError? {
        guard let ckError = error as? CKError else { return nil }
        if ckError.code == .serverRecordChanged { return ckError }
        if ckError.code == .partialFailure,
           let partial = ckError.partialErrorsByItemID?[recordID] as? CKError,
           partial.code == .serverRecordChanged {
            return partial
        }
        return nil
    }

    /// Owner delete removes the shared record — CloudKit cascades this to end the share
    /// for every participant. Participant delete never touches the shared record, only
    /// the local CloudLink — otherwise one recipient could destroy the timer for
    /// everyone. Either way the local CloudLink entry is dropped immediately; this
    /// doesn't wait on the network round trip.
    /// `leavingShare`: a participant also leaves the share (Remove from My Timers, once
    /// its Undo is over). False for Not Now on an offered share: that only hides it, so
    /// a one-time invite isn't used up by declining.
    static func pushDelete(id: String, leavingShare: Bool = true) {
        guard let link = CloudLinkStore.get(timerID: id) else { return }
        defer { CloudLinkStore.remove(timerID: id); SyncBase.remove(timerID: id) }
        guard link.isOwner else {
            CloudLinkStore.markLeft(timerID: id)
            if leavingShare {
                CloudLinkStore.addPendingLeave(link)
                // The link goes first: `leaveShare` reads a link still there as a re-join
                // and would drop its own leave.
                CloudLinkStore.remove(timerID: id)
                DispatchQueue.global(qos: .utility).async { leaveShare(link) }
            }
            return
        }

        CloudLinkStore.addPendingDelete(link)
        // The Undo window's left mark goes: the queued delete keeps pulls off the record
        // now, and left in place the mark kept a copy re-added later from a link from
        // ever syncing (sync audit #5).
        CloudLinkStore.clearLeft(timerID: id)
        deleteOwnedRecord(link)
    }

    /// An upload that must not stay (a share was joined meanwhile, or the timer was
    /// deleted): queued like an owner delete, so a failure (offline) is retried at the
    /// next foreground instead of leaving a stray copy for this person's other devices
    /// (cross-check Y5). Its own key: the timer's id in the queue would make pulls skip
    /// the timer itself, which a joined share keeps.
    static func removeStrayUpload(_ timerID: String) {
        let link = strayUploadLink(timerID)
        CloudLinkStore.addPendingDelete(link)
        deleteOwnedRecord(link)
    }

    /// A save refused because the record is already on iCloud. Pure.
    static func isRecordAlreadyThere(_ error: Error) -> Bool {
        guard let ck = error as? CKError else { return false }
        if ck.code == .serverRecordChanged { return true }
        guard ck.code == .partialFailure, let inner = ck.partialErrorsByItemID?.values else { return false }
        return inner.contains { ($0 as? CKError)?.code == .serverRecordChanged }
    }

    /// Whether a queued stray upload is a live timer's record now. Pure.
    static func strayUploadIsLive(linkNow: CloudLink?, stored: Bool, recordName: String) -> Bool {
        stored && linkNow?.isOwner == true && linkNow?.recordName == recordName
    }

    /// The queue entry for `removeStrayUpload`. Pure.
    static func strayUploadLink(_ timerID: String) -> CloudLink {
        CloudLink(timerID: CloudLinkStore.strayUploadPrefix + timerID, recordName: timerID, zoneName: zoneName,
                  zoneOwnerName: CKCurrentUserDefaultName, isOwner: true, shareRecordName: nil)
    }

    /// Re-sends owner deletes that haven't reached the server yet (see
    /// `CloudLinkStore.pendingDeletes`). Main app, on launch/foreground.
    static func retryPendingDeletes() {
        CloudLinkStore.pendingDeletes().forEach(deleteOwnedRecord)
        CloudLinkStore.pendingLeaves().forEach(leaveShare)
    }

    /// A queued leave still applies: the timer wasn't joined again (no link, "left"
    /// still marked) and no accept of it is running.
    static func leaveStillWanted(currentLink: CloudLink?, hasLeft: Bool, acceptInFlight: Bool) -> Bool {
        currentLink == nil && hasLeft && !acceptInFlight
    }

    /// A queued leave that can't go now but may later: an accept of it is running. If
    /// that accept lands, its re-join drops the leave (`clearLeft`); if not, the next
    /// retry sends it.
    static func leaveWaits(currentLink: CloudLink?, hasLeft: Bool, acceptInFlight: Bool) -> Bool {
        currentLink == nil && hasLeft && acceptInFlight
    }

    /// Leaves a share as Remove Me does: deletes the CKShare from this account's shared
    /// database (the owner's record stays). An older participant link without the
    /// share's name reads it from the root record first.
    private static func leaveShare(_ link: CloudLink) {
        let current = CloudLinkStore.get(timerID: link.timerID)
        let hasLeft = CloudLinkStore.hasLeft(timerID: link.timerID)
        let accepting = CloudLinkStore.isAcceptInFlight(timerID: link.timerID)
        guard leaveStillWanted(currentLink: current, hasLeft: hasLeft, acceptInFlight: accepting) else {
            if !leaveWaits(currentLink: current, hasLeft: hasLeft, acceptInFlight: accepting) {
                CloudLinkStore.removePendingLeave(timerID: link.timerID)
            }
            return
        }
        let zoneID = CKRecordZone.ID(zoneName: link.zoneName, ownerName: link.zoneOwnerName)
        let database = container.sharedCloudDatabase
        func delete(_ shareID: CKRecord.ID) {
            let operation = CKModifyRecordsOperation(recordsToSave: nil, recordIDsToDelete: [shareID])
            operation.modifyRecordsResultBlock = { result in
                switch result {
                case .success:
                    log("left share for \(link.timerID)")
                    CloudLinkStore.removePendingLeave(timerID: link.timerID)
                case .failure(let error):
                    if isAlreadyGone(error) {
                        CloudLinkStore.removePendingLeave(timerID: link.timerID)
                    } else {
                        log("leave(\(link.timerID)) failed, will retry: \(error)")
                    }
                }
            }
            database.add(operation)
        }
        if let shareName = link.shareRecordName {
            return delete(CKRecord.ID(recordName: shareName, zoneID: zoneID))
        }
        database.fetch(withRecordID: CKRecord.ID(recordName: link.recordName, zoneID: zoneID)) { record, error in
            if let shareID = record?.share?.recordID { return delete(shareID) }
            if let error, isAlreadyGone(error) { CloudLinkStore.removePendingLeave(timerID: link.timerID) }
            else { log("leave(\(link.timerID)) couldn't read its share: \(String(describing: error))") }
        }
    }

    private static func deleteOwnedRecord(_ link: CloudLink) {
        // A stray upload whose record is a stored timer's own again (Undo, its link
        // re-opened, another device linked it): never deleted (cross-check of Y5).
        if link.timerID.hasPrefix(CloudLinkStore.strayUploadPrefix) {
            let timerID = String(link.timerID.dropFirst(CloudLinkStore.strayUploadPrefix.count))
            if strayUploadIsLive(linkNow: CloudLinkStore.get(timerID: timerID), stored: TimerStore.loadAll().contains { $0.id == timerID },
                                 recordName: link.recordName) {
                CloudLinkStore.removePendingDelete(timerID: link.timerID)
                return
            }
        }
        let zoneID = CKRecordZone.ID(zoneName: link.zoneName, ownerName: link.zoneOwnerName)
        let recordID = CKRecord.ID(recordName: link.recordName, zoneID: zoneID)
        let operation = CKModifyRecordsOperation(recordsToSave: nil, recordIDsToDelete: [recordID])
        operation.modifyRecordsResultBlock = { result in
            switch result {
            case .success:
                CloudLinkStore.removePendingDelete(timerID: link.timerID)
            case .failure(let error):
                // Already gone (deleted elsewhere, zone removed) counts as done; anything
                // else stays queued for the next foreground.
                if isAlreadyGone(error) {
                    CloudLinkStore.removePendingDelete(timerID: link.timerID)
                } else {
                    log("pushDelete(\(link.timerID)) failed, will retry: \(error)")
                }
            }
        }
        container.privateCloudDatabase.add(operation)
    }

    static func isAlreadyGone(_ error: Error) -> Bool {
        guard let ckError = error as? CKError else { return false }
        let gone: Set<CKError.Code> = [.unknownItem, .zoneNotFound, .userDeletedZone]
        if gone.contains(ckError.code) { return true }
        if ckError.code == .partialFailure, let partial = ckError.partialErrorsByItemID, !partial.isEmpty {
            return partial.values.allSatisfy { isAlreadyGone($0) }
        }
        return false
    }

    // MARK: - Pull remote changes down

    /// Main app only — called from the silent-push handler and from foreground-activate.
    /// Walks both databases via the change-token APIs (not CKQuerySubscription, which
    /// doesn't work on the shared database) so deletes are reported explicitly rather
    /// than inferred from a failed fetch.
    ///
    /// `peek`: read the changes without moving any change token or dropping links — for
    /// the notification service extension, which only describes a change. The app's own
    /// pull (woken by the same push, or on opening) must still see it, or it would never
    /// re-arm the AlarmKit alarm for it.
    ///
    /// `forMessages` (a peek from the Messages extension, 1.0.14 owner's calls #6/#9):
    /// hands over only timers that already have a CloudLink here — the person's own
    /// records another device synced stay for the app's pull, which links them (stored
    /// unlinked, Delete there was local only and a Pause couldn't upload) — and records a
    /// share another of the person's devices made on an owner link, so Messages offers
    /// "Delete for Everyone" with its confirmation instead of a plain Delete that deleted
    /// it for everyone.
    ///
    /// `linksOwnRecords` (the notification service's peek, 1.0.14): links the person's
    /// own records another device synced as the app's pull would (owner link with its
    /// share, only while Sync with iCloud is on), so the copy it stores isn't unlinked —
    /// Delete in Messages or a widget then reaches the record, a Pause uploads, and the
    /// app's pull finds the link already there. It still never saves a token or drops a
    /// link.
    static func pullChanges(peek: Bool = false, forMessages: Bool = false, linksOwnRecords: Bool = false, gateDone: Bool = false, completion: @escaping (_ updated: [TimerPayload], _ deletedIDs: [String]) -> Void) {
        // A pull that can delete (the app's, Messages' peek) waits for this process's
        // first account check: started beside it, a pull right after a switch of Apple
        // ID ran on the old account's links and tokens, found its records missing in
        // the new account, and deleted the old account's timers from the phone, where
        // they should stay as local ones (deeper audit G4). Never in the test host,
        // which skips the account check on purpose.
        if !gateDone, !peek || forMessages, !accountChecked.withLock({ $0 }),
           ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            whenAccountChecked {
                pullChanges(peek: peek, forMessages: forMessages, linksOwnRecords: linksOwnRecords, gateDone: true, completion: completion)
            }
            return
        }
        // The app's own pulls (foreground, push handler, pullRequested) run one at a
        // time: two at once could store the older pull's copies last. A request made
        // while one runs waits for it and gets one follow-up pull, shared by everyone
        // who asked meanwhile. Peeks (Messages, notification service) are other
        // processes and save no tokens.
        if !peek {
            guard let generation = appPulls.begin(completion) else { return }
            runPull(peek: false, forMessages: false, linksOwnRecords: false,
                    stillCurrent: { appPulls.isCurrent(generation) }) { updated, deletedIDs in
                completion(updated, deletedIDs)
                drainWaitingPulls(after: generation)
            }
            return
        }
        runPull(peek: peek, forMessages: forMessages, linksOwnRecords: linksOwnRecords, completion: completion)
    }

    typealias PullCompletion = (_ updated: [TimerPayload], _ deletedIDs: [String]) -> Void

    /// Serializes this process's non-peek pulls (see `pullChanges`). A pull running
    /// longer than `stuckAfter` (a hung network operation) no longer holds the others
    /// back: the next request starts its own, and the stuck one's finish is ignored.
    final class PullGate: @unchecked Sendable {
        static let stuckAfter: TimeInterval = 60
        private let lock = NSLock()
        private var running: (generation: Int, since: Date)?
        private var generation = 0
        private var waiting: [PullCompletion] = []

        /// A generation to pass to `finish`: start a pull now. nil: one is running;
        /// `completion` waits for the next.
        func begin(_ completion: @escaping PullCompletion, now: Date = Date()) -> Int? {
            lock.withLock {
                if let running, now.timeIntervalSince(running.since) < Self.stuckAfter {
                    waiting.append(completion)
                    return nil
                }
                generation += 1
                running = (generation, now)
                return generation
            }
        }

        /// The pull of `generation` still holds the gate (wasn't overtaken as stuck).
        func isCurrent(_ checked: Int) -> Bool {
            lock.withLock { running?.generation == checked }
        }

        /// The pull of `generation` finished. Returns those who asked meanwhile and the
        /// generation of their one follow-up pull (which holds the gate), or nothing and
        /// the gate is free. A stuck pull finishing late gets nothing and changes nothing.
        func finish(_ finished: Int, now: Date = Date()) -> (generation: Int, completions: [PullCompletion])? {
            lock.withLock {
                guard running?.generation == finished else { return nil }
                guard !waiting.isEmpty else { running = nil; return nil }
                let next = waiting
                waiting = []
                generation += 1
                running = (generation, now)
                return (generation, next)
            }
        }
    }

    static let appPulls = PullGate()

    private static func drainWaitingPulls(after finished: Int) {
        guard let next = appPulls.finish(finished) else { return }
        runPull(peek: false, forMessages: false, linksOwnRecords: false,
                stillCurrent: { appPulls.isCurrent(next.generation) }) { updated, deletedIDs in
            // Each waiting caller saves what it's handed (same copies, same turn on main).
            for completion in next.completions { completion(updated, deletedIDs) }
            drainWaitingPulls(after: next.generation)
        }
    }

    /// `stillCurrent`: asked once the pull has its results, before it writes anything.
    /// False for an app pull overtaken as stuck (`PullGate`): what it fetched is older
    /// than what the newer pull stored, so it writes no base or token and hands over
    /// nothing — a base without its stored copy let a later tap undo someone's change.
    private static func runPull(peek: Bool, forMessages: Bool, linksOwnRecords: Bool, stillCurrent: @escaping () -> Bool = { true }, completion: @escaping PullCompletion) {
        let pullStarted = Date()
        let group = DispatchGroup()
        var updated: [TimerPayload] = []
        var deletedIDs: [String] = []
        let lock = NSLock()
        let batch = PullBatch()
        // Only Messages records shares on existing owner links (#9, wording). The
        // notification service runs while Timer is in front: leave those to the app's
        // pull, which posts permissionsChanged for them. A link it creates carries the
        // record's share name anyway.
        batch.learnsOwnerShares = peek && forMessages
        batch.linksOwnRecords = peek && linksOwnRecords
        batch.checksOwnerSharing = peek && forMessages
        if batch.checksOwnerSharing { ownerSharingChecked = false }

        for scope in SyncScope.allCases {
            group.enter()
            pullChanges(scope: scope, peek: peek, batch: batch) { u, d in
                lock.lock()
                updated.append(contentsOf: u)
                deletedIDs.append(contentsOf: d)
                lock.unlock()
                group.leave()
            }
        }

        group.notify(queue: .main) {
            // A share this device left (participant delete) keeps reporting changes —
            // don't resurrect it. See CloudLinkStore.markLeft.
            // Nor a timer whose push this process still has in flight: storing the pulled
            // copy erased that tap here (the phone showed it running, and rang, while
            // everyone else saw it paused) and the push's settle then saw an outside
            // change and left it. Its settle stores the server's copy instead, with the
            // pulled change merged in (`settle`).
            // Nor one whose link went away while the pull ran (Delete for Everyone, a
            // remote delete, an account change): checked when each record arrived, so a
            // delete between that and now stored it again, unlinked — and with Sync with
            // iCloud on, its next push uploaded it again.
            let notLeft = updated.filter { !CloudLinkStore.hasLeft(timerID: $0.id) && !batch.lostLink($0.id)
                && handsOver(forMessages: forMessages, linkedHere: CloudLinkStore.get(timerID: $0.id) != nil) }
            let storedNow = Dictionary(TimerStore.loadAll().map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let kept = notLeft.filter { !pullSkipsForPush(timerID: $0.id, pullStarted: pullStarted) }
                .map { keepingLocalRun(pulled: $0, stored: storedNow[$0.id], isShared: keepsLocalRun(timerID: $0.id), at: Date()) }
            // Bases and change tokens are written here, together with the stored copies
            // the caller saves synchronously in `completion` — not as records arrived.
            // A base written early, before the stored copy, made a tap in that gap push
            // the old values as this phone's edits (undoing another phone's change); a
            // token saved early skipped records if the process ended before storing them.
            // A copy skipped for a push in flight keeps this pull's tokens unsaved, so the
            // next pull reports that change again if the push fails before it settles.
            // Removed with Undo still offered (app or Messages): a pull that skipped
            // its change keeps its tokens, so Undo doesn't lose that change for good.
            guard stillCurrent() else {
                log("pull overtaken as stuck: writing nothing")
                return completion([], [])
            }
            // E4: the app's pull removes what it hands over (a peek's caller decides:
            // Messages notes before its own deletions, the notification service deletes
            // nothing). Before `removeGoneLinks`, which drops the links it reads.
            if !peek {
                noteGoneShares(deletedIDs: deletedIDs)
                // An unanswered offer of a timer deleted for everyone isn't offered again
                // with its stale snapshot (audit 2026-12-20).
                for id in deletedIDs { UnansweredOffers.remove(id) }
            }
            batch.removeGoneLinks()
            let heldForUndo = updated.contains { CloudLinkStore.isUndoPending(timerID: $0.id) }
            let tokens = kept.count == notLeft.count && !heldForUndo
            guard peek else {
                batch.commit(basesFor: Set(kept.map(\.id)), tokens: tokens)
                return completion(kept, deletedIDs)
            }
            // A peek's caller saves in `completion` (synchronously), and only over the
            // copy it read before (`TimerStore.save(_:ifStillMatching:)`). Its bases go
            // after, only for copies now stored as pulled: written first, a caller that
            // then didn't save (overtaken, or the notification service ending) left a base
            // describing a copy never stored (cross-check Y2).
            completion(kept, deletedIDs)
            let after = Dictionary(TimerStore.loadAll().map { ($0.id, $0.advancedSequence()) }, uniquingKeysWith: { first, _ in first })
            batch.commit(basesFor: peekBasedIDs(kept, storedAfter: after), tokens: tokens)
        }
    }

    /// The copies a peek writes bases for: those stored as pulled once its caller saved.
    /// Pure.
    static func peekBasedIDs(_ kept: [TimerPayload], storedAfter: [String: TimerPayload]) -> Set<String> {
        Set(kept.filter { pulled in storedAfter[pulled.id].map { !pulledCopyDiffers(stored: $0, pulled: pulled) } ?? false }.map(\.id))
    }

    /// E4 (owner's pick B): which of the deletions a pull hands over were timers shared
    /// with this person, by label: a participant link, never one this person left, and
    /// only a timer still stored here (one already removed has nothing to tell).
    static func goneShareLabels(_ deletedIDs: [String], links: [String: CloudLink], left: Set<String>,
                                labels: [String: String]) -> [String: String] {
        var gone: [String: String] = [:]
        for id in deletedIDs where links[id]?.isOwner == false && !left.contains(id) {
            if let label = labels[id] { gone[id] = label }
        }
        return gone
    }

    /// Records them for the app to tell once (`CloudLinkStore.takeGoneShares`). Call it
    /// before deleting the stored copies and links.
    static func noteGoneShares(deletedIDs: [String]) {
        guard !deletedIDs.isEmpty else { return }
        let links = Dictionary(deletedIDs.compactMap { id in CloudLinkStore.get(timerID: id).map { (id, $0) } }, uniquingKeysWith: { first, _ in first })
        let left = Set(deletedIDs.filter { CloudLinkStore.hasLeft(timerID: $0) })
        let labels = Dictionary(TimerStore.loadAll().map { ($0.id, $0.label) }, uniquingKeysWith: { first, _ in first })
        CloudLinkStore.noteGoneShares(goneShareLabels(deletedIDs, links: links, left: left, labels: labels))
    }

    /// Main thread, this process: the latest Messages peek read every change to this
    /// person's own records (the owner scope, complete), so an owner link's share is
    /// known here. False while that peek runs, when it failed (offline) and before any.
    static var ownerSharingChecked = false

    /// Delete in Messages on this person's own record: a known share gets "Delete for
    /// Everyone"; an own iCloud record whose sharing isn't known yet (#9: before the
    /// bubble's check answers, or offline) gets "Delete everywhere?" — another device may
    /// have shared it. Known unshared, or a local timer: plain Delete, as in the app.
    enum DeletePrompt: Equatable { case none, forEveryone, everywhere }
    static func deletePrompt(isOwner: Bool, isShared: Bool, linked: Bool, sharingChecked: Bool) -> DeletePrompt {
        guard linked, isOwner else { return .none }
        if isShared { return .forEveryone }
        return sharingChecked ? .none : .everywhere
    }

    /// Whether a pulled copy goes to the caller: a Messages peek takes only timers
    /// already linked here; the app's pull and the notification service take all.
    static func handsOver(forMessages: Bool, linkedHere: Bool) -> Bool {
        !forMessages || linkedHere
    }

    /// What a pull writes once its results are handed to the caller (see above).
    final class PullBatch: @unchecked Sendable {
        private let lock = NSLock()
        /// `tokenGeneration` when this pull began.
        let startGeneration = CloudSyncController.currentTokenGeneration()
        /// False once tokens were cleared from outside while this pull ran (Y6).
        var mayCommitTokens: Bool { CloudSyncController.currentTokenGeneration() == startGeneration }
        private var bases: [String: CKRecord] = [:]
        private var tokens: [String: CKServerChangeToken] = [:]

        private var linked: Set<String> = []

        /// A Messages peek records a share another device made on an owner link
        /// (`pullChanges(forMessages:)`); other peeks never touch links.
        var learnsOwnerShares = false
        /// A notification-service peek links own records synced from another device
        /// (`pullChanges(linksOwnRecords:)`).
        var linksOwnRecords = false
        /// A Messages peek: sets `ownerSharingChecked` once the owner scope read through.
        var checksOwnerSharing = false

        func storeBase(_ record: CKRecord, timerID: String) {
            lock.withLock { bases[timerID] = record }
        }

        private var goneLinks: Set<String> = []
        /// A link whose zone was deleted: removed when the pull commits.
        func noteGoneLink(_ timerID: String) { lock.withLock { _ = goneLinks.insert(timerID) } }
        func removeGoneLinks() {
            for id in lock.withLock({ goneLinks }) { CloudLinkStore.remove(timerID: id) }
        }

        /// The timer had a CloudLink when its record arrived.
        func noteLinked(_ timerID: String) {
            lock.withLock { _ = linked.insert(timerID) }
        }

        /// Linked when its record arrived, unlinked now: removed while the pull ran.
        func lostLink(_ timerID: String) -> Bool {
            lock.withLock { linked.contains(timerID) } && CloudLinkStore.get(timerID: timerID) == nil
        }

        func saveToken(_ token: CKServerChangeToken, key: String) {
            lock.withLock { tokens[key] = token }
        }

        /// Forgets a token queued for `key` (it expired and was cleared meanwhile).
        func dropToken(key: String) {
            lock.withLock { tokens[key] = nil }
        }

        func commit(basesFor ids: Set<String>, tokens saveTokens: Bool = true) {
            let (bases, tokens) = lock.withLock { (self.bases, self.tokens) }
            for (id, record) in bases where ids.contains(id) { SyncBase.store(record, timerID: id) }
            guard saveTokens else { return }
            // The check and the saves under the lock a clear holds (Y6): checked first
            // and saved after a clear ran in between, the old tokens came back.
            CloudSyncController.tokenWrites.withLock {
                guard mayCommitTokens else { return }
                for (key, token) in tokens { CloudSyncController.saveToken(token, key: key) }
            }
        }

        /// The tokens this pull would save (tests).
        var queuedTokenKeys: Set<String> { lock.withLock { Set(tokens.keys) } }
    }

    /// `isRetry` bounds the `.changeTokenExpired` recovery below to a single re-run.
    /// `ignoringTokens`: fetch from scratch without touching the stored tokens — how a
    /// peek recovers from an expired token (Messages peeks too, and a person who rarely
    /// opens the app would otherwise see every Messages pull fail until it does).
    private static func pullChanges(scope: SyncScope, isRetry: Bool = false, peek: Bool = false, ignoringTokens: Bool = false, batch: PullBatch, completion: @escaping ([TimerPayload], [String]) -> Void) {
        let database = scope.database
        let tokenKey = "dbChangeToken.\(scope.rawValue)"

        let previousToken = ignoringTokens ? nil : loadToken(key: tokenKey)
        let dbOp = CKFetchDatabaseChangesOperation(previousServerChangeToken: previousToken)
        var changedZoneIDs: [CKRecordZone.ID] = []
        var deletedZoneIDs: [CKRecordZone.ID] = []

        dbOp.recordZoneWithIDChangedBlock = { zoneID in changedZoneIDs.append(zoneID) }
        dbOp.recordZoneWithIDWasDeletedBlock = { zoneID in deletedZoneIDs.append(zoneID) }
        // Purged (the user removed the app's iCloud data) or wiped by an encrypted-data
        // reset: just as gone, and never reported as a plain deletion.
        dbOp.recordZoneWithIDWasPurgedBlock = { zoneID in deletedZoneIDs.append(zoneID) }
        dbOp.recordZoneWithIDWasDeletedDueToUserEncryptedDataResetBlock = { zoneID in deletedZoneIDs.append(zoneID) }
        // Deliberately no `changeTokenUpdatedBlock` save: the database token is only
        // persisted once every changed zone's records have actually been fetched (see
        // below). Saving it any earlier meant a failed zone fetch was never retried —
        // the next pull started *after* the change that named that zone, so those
        // records were silently skipped forever.
        dbOp.fetchDatabaseChangesResultBlock = { result in
            let databaseToken: CKServerChangeToken
            switch result {
            case .success(let value):
                databaseToken = value.serverChangeToken
            case .failure(let error):
                // An expired token fails every fetch that reuses it, so without this
                // reset live sync dies silently and permanently for this scope.
                if !isRetry, (error as? CKError)?.code == .changeTokenExpired {
                    log("pullChanges(\(scope.rawValue)) database token expired — refetching from scratch")
                    // A peek reads from scratch but leaves the token for the app's own
                    // pull to clear and replace.
                    if !peek {
                        batch.dropToken(key: tokenKey)
                        clearToken(key: tokenKey)
                    }
                    pullChanges(scope: scope, isRetry: true, peek: peek, ignoringTokens: peek, batch: batch, completion: completion)
                    return
                }
                log("pullChanges(\(scope.rawValue)) fetchDatabaseChanges failed: \(error)")
                completion([], [])
                return
            }

            // From scratch, CloudKit lists the zones that exist and reports no deletions:
            // a shared zone that went while this phone had no token (a share stopped
            // during an account change or a token reset) was never noticed, and its links
            // stayed frozen (audit 2026-12-19, Y9). A linked shared zone it didn't list is
            // asked about directly, and is gone only if CloudKit says so. The app's pull
            // only (peeks never drop anything); never a link being accepted or undone.
            let unlisted = (previousToken == nil && !peek && scope == .participant)
                ? Self.sharedZonesMissing(listed: changedZoneIDs, links: CloudLinkStore.all().values.filter {
                    !CloudLinkStore.isAcceptInFlight(timerID: $0.timerID) && !CloudLinkStore.isUndoPending(timerID: $0.timerID)
                  }).filter { !deletedZoneIDs.contains($0) }
                : []
            confirmZonesGone(unlisted, in: database) { gone, sure in
                for zone in gone {
                    log("pullChanges(\(scope.rawValue)): linked zone \(zone.zoneName) no longer exists")
                    deletedZoneIDs.append(zone)
                }
                // A fully-deleted zone means every timer that lived in it is gone —
                // reconcile by scanning CloudLinkStore for any link pointing at that zone.
                var deletedIDs: [String] = []
                if !deletedZoneIDs.isEmpty {
                    for (timerID, link) in CloudLinkStore.all()
                    where deletedZoneIDs.contains(where: { zone($0, holds: link, isPrivate: scope == .owner) }) {
                        deletedIDs.append(timerID)
                        // Removed at the commit, with the deletions handed over: removed here,
                        // a pull overtaken as stuck handed nothing over and left the timers as
                        // unlinked copies (audit 2026-12-19, Y11).
                        if !peek { batch.noteGoneLink(timerID) }
                    }
                }

                let markChecked = {
                    guard batch.checksOwnerSharing, scope == .owner else { return }
                    DispatchQueue.main.async { ownerSharingChecked = true }
                }
                guard !changedZoneIDs.isEmpty else {
                    if !peek && sure { batch.saveToken(databaseToken, key: tokenKey) }
                    markChecked()
                    completion([], deletedIDs)
                    return
                }
                fetchZoneChanges(changedZoneIDs, database: database, peek: peek, ignoringTokens: ignoringTokens, batch: batch) { updated, deleted, complete in
                    if complete && !peek && sure {
                        batch.saveToken(databaseToken, key: tokenKey)
                    }
                    if complete { markChecked() }
                    completion(updated, deletedIDs + deleted)
                }
            }
        }
        database.add(dbOp)
    }

    /// Asks CloudKit about each zone: `gone` holds those it reports missing or deleted;
    /// `sure` is false when any answer was something else (offline, throttled), so the
    /// caller keeps its database token and asks again next pull.
    private static func confirmZonesGone(_ zones: [CKRecordZone.ID], in database: CKDatabase, completion: @escaping (_ gone: [CKRecordZone.ID], _ sure: Bool) -> Void) {
        guard !zones.isEmpty else { return completion([], true) }
        let operation = CKFetchRecordZonesOperation(recordZoneIDs: zones)
        let found = OSAllocatedUnfairLock(initialState: (gone: [CKRecordZone.ID](), sure: true))
        operation.perRecordZoneResultBlock = { zoneID, result in
            found.withLock { state in
                let verdict: ZoneVerdict
                switch result {
                case .success: verdict = .exists
                case .failure(let error): verdict = zoneFetchVerdict(error as? CKError, succeeded: false)
                }
                switch verdict {
                case .gone: state.gone.append(zoneID)
                case .exists: break
                case .unknown: state.sure = false
                }
            }
        }
        operation.fetchRecordZonesResultBlock = { result in
            let state = found.withLock { $0 }
            if case .failure(let error) = result, state.gone.isEmpty, (error as? CKError)?.code != .partialFailure {
                return completion([], false)
            }
            completion(state.gone, state.sure)
        }
        database.add(operation)
    }

    enum ZoneVerdict: Equatable { case gone, exists, unknown }
    static func zoneFetchVerdict(_ error: CKError?, succeeded: Bool) -> ZoneVerdict {
        if succeeded { return .exists }
        switch error?.code {
        case .zoneNotFound?, .userDeletedZone?, .unknownItem?: return .gone
        default: return .unknown
        }
    }

    /// Shared zones participant links point at that a from-scratch fetch of the shared
    /// database didn't list.
    static func sharedZonesMissing(listed: [CKRecordZone.ID], links: [CloudLink]) -> [CKRecordZone.ID] {
        let zones = Set(links.filter { !$0.isOwner }.map { CKRecordZone.ID(zoneName: $0.zoneName, ownerName: $0.zoneOwnerName) })
        return zones.filter { zone in !listed.contains(zone) }.sorted { $0.ownerName < $1.ownerName }
    }

    /// `complete` is false when any zone's changes couldn't be fetched (other than the
    /// zone itself being gone) — the caller then keeps its old database token so the
    /// next pull reports those zones again. A zone whose own token expired is retried
    /// once immediately from a nil token, same recovery as the database level.
    private static func fetchZoneChanges(_ zoneIDs: [CKRecordZone.ID], database: CKDatabase, isRetry: Bool = false, peek: Bool = false, ignoringTokens: Bool = false, batch: PullBatch, completion: @escaping ([TimerPayload], [String], _ complete: Bool) -> Void) {
        var configs: [CKRecordZone.ID: CKFetchRecordZoneChangesOperation.ZoneConfiguration] = [:]
        // Zones fetched from scratch: they report no deletions (`linksMissingAfterRefetch`).
        var fromScratch: Set<CKRecordZone.ID> = []
        for zoneID in zoneIDs {
            let token = ignoringTokens ? nil : loadToken(key: zoneTokenKey(zoneID))
            if token == nil { fromScratch.insert(zoneID) }
            configs[zoneID] = CKFetchRecordZoneChangesOperation.ZoneConfiguration(previousServerChangeToken: token)
        }
        var seen: [CKRecordZone.ID: Set<String>] = [:]
        var fetchedWhole: Set<CKRecordZone.ID> = []

        let operation = CKFetchRecordZoneChangesOperation(recordZoneIDs: zoneIDs, configurationsByRecordZoneID: configs)
        var updated: [TimerPayload] = []
        var deletedIDs: [String] = []
        var expiredZoneIDs: [CKRecordZone.ID] = []
        // Zones where a record failed to download: their token must not move past it,
        // or that record is skipped until its next change.
        var failedZoneIDs: Set<CKRecordZone.ID> = []
        var complete = true

        operation.recordWasChangedBlock = { recordID, result in
            seen[recordID.zoneID, default: []].insert(recordID.recordName)
            switch result {
            case .success(let record):
                if let share = record as? CKShare {
                    // The owner switched "view only" / "can make changes" in Manage
                    // Sharing — apply it so open screens update without a restart. Not
                    // when peeking: the app must still see the change to re-arm.
                    if !peek, let permission = share.currentUserParticipant?.permission {
                        applyPermission(permission, shareRecordName: share.recordID.recordName)
                    }
                    // The owner's own share changed (someone joined, left or asked to join).
                    if database === container.privateCloudDatabase {
                        collectAccessRequests(share)
                        if !peek { ownerShareChanged?(share) }
                    }
                } else if let payload = makePayload(from: record) {
                    // Deleted here, delete still queued (offline): a participant's change
                    // reaching the owner's zone first must not bring it back.
                    if CloudLinkStore.pendingDeletes().contains(where: { $0.timerID == payload.id }) { return }
                    // A private-zone copy of a timer this device joined as a participant
                    // is a stray (an `adoptOwnTimer` upload that raced the accept): the
                    // share is authoritative, never this copy.
                    if database === container.privateCloudDatabase,
                       ignoresPrivateZoneChange(link: CloudLinkStore.get(timerID: payload.id)) { return }
                    // A shared record of the same id this phone follows elsewhere (its own
                    // timer, or another share of a copy) never replaces it (sync audit #2).
                    if database === container.sharedCloudDatabase,
                       ignoresSharedZoneChange(link: CloudLinkStore.get(timerID: payload.id), zoneID: recordID.zoneID) {
                        log("fetchZoneChanges: \(payload.id) is followed elsewhere; ignoring this shared copy")
                        return
                    }
                    // Another of this person's devices shared a synced timer: mark this
                    // device's owner link shared too, or it treats the timer as merely
                    // synced — plain Delete, no confirmation, which deletes the record for
                    // every participant. Upgrade only: a pull overlapping this device's own
                    // share creation could otherwise mark a just-shared timer unshared.
                    // Also replaces an older share's name (stopped and re-shared there), or
                    // the foreground check would find the old share gone and downgrade a
                    // timer that is still shared.
                    // A share this person stopped is never written back (M5).
                    let pulledShare = CloudLinkStore.isStoppedShare(record.share?.recordID.recordName) ? nil : record.share?.recordID.recordName
                    if database === container.privateCloudDatabase, !peek || batch.learnsOwnerShares,
                       let updatedLink = ownerLink(CloudLinkStore.get(timerID: payload.id), afterPullingShare: pulledShare) {
                        CloudLinkStore.set(updatedLink)
                        DispatchQueue.main.async { NotificationCenter.default.post(name: permissionsChanged, object: [updatedLink.timerID]) }
                    }
                    // ...and the reverse, Stop Sharing on another device: the record comes
                    // back without a share. Not trusted on its own (this pull may predate a
                    // share this device just made) — the server must confirm the share
                    // record is gone first.
                    if database === container.privateCloudDatabase, !peek, record.share == nil,
                       let link = CloudLinkStore.get(timerID: payload.id), link.isOwner, let shareName = link.shareRecordName {
                        dropShareIfGone(timerID: link.timerID, shareRecordName: shareName, zoneID: recordID.zoneID)
                    }
                    // Another of this person's devices synced a timer (D12): link it so
                    // changes made here go back up.
                    if database === container.privateCloudDatabase, CloudLinkStore.get(timerID: payload.id) == nil {
                        // Own records with no share are another of this person's devices
                        // syncing (D12): only taken in while "Sync with iCloud" is on here,
                        // or a device with it off would still receive every timer.
                        guard syncOwnTimers || pulledShare != nil else { return }
                        if !peek || batch.linksOwnRecords {
                            CloudLinkStore.set(CloudLink(timerID: payload.id, recordName: recordID.recordName, zoneName: recordID.zoneID.zoneName,
                                                         zoneOwnerName: recordID.zoneID.ownerName, isOwner: true,
                                                         shareRecordName: pulledShare))
                        }
                    }
                    // A share accepted on another of this person's devices: accepted shares
                    // belong to the iCloud account, so it shows up in this device's shared
                    // database with no link here. Link it as the participant it is — never
                    // store it unlinked, where Delete wouldn't mark it left (the owner's next
                    // change brought it back), changes never reached the share, and a
                    // view-only share was editable. A peek leaves that to the app's pull.
                    if database === container.sharedCloudDatabase, CloudLinkStore.get(timerID: payload.id) == nil {
                        guard !peek, !CloudLinkStore.hasLeft(timerID: payload.id) else { return }
                        CloudLinkStore.set(participantLink(timerID: payload.id, recordID: recordID,
                                                           shareRecordName: record.share?.recordID.recordName))
                        if declinesJoin?(payload.id) == true {
                            log("fetchZoneChanges: \(payload.id) let in after Stop Waiting; hidden here")
                            pushDelete(id: payload.id, leavingShare: false)
                            return
                        }
                        refreshPermissions(for: [payload.id])
                    }
                    // A flattened copy of a sequence this phone can't send (its own echo,
                    // or another device's change to that flat copy) never replaces it.
                    if pulledCopyLosesSequence(stored: TimerStore.loadAll().first(where: { $0.id == payload.id }), pulled: payload) {
                        log("fetchZoneChanges: kept the stored sequence of \(payload.id) over a copy without it")
                        return
                    }
                    // Every caller stores what this returns (peeks too), so the base moves
                    // with the stored copy — written with it, when the pull completes.
                    batch.storeBase(record, timerID: payload.id)
                    if CloudLinkStore.get(timerID: payload.id) != nil { batch.noteLinked(payload.id) }
                    updated.append(payload)
                } else {
                    log("fetchZoneChanges: record \(recordID.recordName) fetched but unparseable")
                }
            case .failure(let error):
                log("fetchZoneChanges: record \(recordID.recordName) failed: \(error)")
                failedZoneIDs.insert(recordID.zoneID)
                complete = false
            }
        }
        operation.recordWithIDWasDeletedBlock = { recordID, _ in
            // A deletion in this person's private zone only applies to timers linked
            // here: with "Sync with iCloud" off, another device deleting its own copy
            // must not delete this device's timer of the same id.
            // Nor to a timer joined as a participant: its private copy is a stray that
            // `adoptOwnTimer` deletes again, and that must not remove the shared timer.
            if database === container.privateCloudDatabase,
               !appliesPrivateZoneDeletion(link: CloudLinkStore.get(timerID: recordID.recordName)) { return }
            // Nor a shared deletion to a timer followed elsewhere: deleting a copy someone
            // shared removed this person's own timer of that id (sync audit #2).
            if database === container.sharedCloudDatabase,
               ignoresSharedZoneChange(link: CloudLinkStore.get(timerID: recordID.recordName), zoneID: recordID.zoneID) { return }
            deletedIDs.append(recordID.recordName)
            SyncBase.remove(timerID: recordID.recordName)
        }
        operation.recordZoneChangeTokensUpdatedBlock = { zoneID, token, _ in
            if let token, !peek, !failedZoneIDs.contains(zoneID) { batch.saveToken(token, key: zoneTokenKey(zoneID)) }
        }
        operation.recordZoneFetchResultBlock = { zoneID, result in
            switch result {
            case .success(let value):
                if !peek, !failedZoneIDs.contains(zoneID) { batch.saveToken(value.serverChangeToken, key: zoneTokenKey(zoneID)) }
                if fromScratch.contains(zoneID), !failedZoneIDs.contains(zoneID) { fetchedWhole.insert(zoneID) }
            case .failure(let error):
                switch (error as? CKError)?.code {
                case .changeTokenExpired?:
                    // A peek refetches from scratch too, but leaves the token for the
                    // app's own pull to clear and replace.
                    if !peek {
                        batch.dropToken(key: zoneTokenKey(zoneID))
                        clearToken(key: zoneTokenKey(zoneID))
                    }
                    expiredZoneIDs.append(zoneID)
                case .zoneNotFound?, .userDeletedZone?:
                    // Gone for good — nothing left to fetch, so this doesn't hold back
                    // the database token (that would refetch a dead zone forever).
                    break
                default:
                    complete = false
                }
                log("fetchZoneChanges: zone \(zoneID.zoneName) failed: \(error)")
            }
        }
        operation.fetchRecordZoneChangesResultBlock = { result in
            if case .failure(let error) = result {
                log("fetchZoneChanges overall failed: \(error)")
                // Per-zone failures can also surface here as an overall .partialFailure;
                // those were already classified in recordZoneFetchResultBlock (a dead
                // zone must not pin the database token), so only other errors count.
                if (error as? CKError)?.code != .partialFailure {
                    complete = false
                }
            }
            // A peek never deletes; the app's own pull does this check. Not in the test
            // host unless the role that tests it asks: on the owner's phone it shares
            // the App Group with the real app and may use the other iCloud environment,
            // where every real link's record reads as missing.
            let isPrivate = database === container.privateCloudDatabase
            let links = Array(CloudLinkStore.all().values)
            let env = ProcessInfo.processInfo.environment
            let checksDeletions = !peek && (env["XCTestConfigurationFilePath"] == nil || env["CLASH_ROLE"] == "refetch-gone")
            let checks = !checksDeletions ? [] : fetchedWhole.map { zoneID in
                (zoneID, linksMissingAfterRefetch(links, zoneID: zoneID, isPrivate: isPrivate, seen: seen[zoneID] ?? [])
                    .filter { !pullSkipsForPush(timerID: $0.timerID) && !CloudLinkStore.isAcceptInFlight(timerID: $0.timerID) })
            }.filter { !$0.1.isEmpty }
            let confirmed = DispatchGroup()
            var proven: [String] = []
            let provenLock = NSLock()
            for (zoneID, missing) in checks {
                confirmed.enter()
                confirmGone(missing, in: zoneID, database: database) { gone in
                    provenLock.lock(); proven.append(contentsOf: gone); provenLock.unlock()
                    confirmed.leave()
                }
            }
            confirmed.notify(queue: .global(qos: .userInitiated)) {
                for id in proven where !deletedIDs.contains(id) {
                    deletedIDs.append(id)
                    SyncBase.remove(timerID: id)
                }
                guard !expiredZoneIDs.isEmpty else {
                    completion(updated, deletedIDs, complete)
                    return
                }
                guard !isRetry else {
                    completion(updated, deletedIDs, false)
                    return
                }
                fetchZoneChanges(expiredZoneIDs, database: database, isRetry: true, peek: peek, ignoringTokens: peek, batch: batch) { retryUpdated, retryDeleted, retryComplete in
                    completion(updated + retryUpdated, deletedIDs + retryDeleted, complete && retryComplete)
                }
            }
        }
        database.add(operation)
    }

    // MARK: - Payload <-> CKRecord

    static func applyFields(from payload: TimerPayload, to record: CKRecord) {
        record["label"] = payload.label as CKRecordValue
        record["endDate"] = payload.endDate as CKRecordValue
        record["duration"] = payload.duration as CKRecordValue
        record["pausedRemaining"] = payload.pausedRemaining as CKRecordValue?
        record["kind"] = payload.kind.rawValue as CKRecordValue
        record["alarmEnabled"] = payload.alarmEnabled as CKRecordValue
        record["vibrationEnabled"] = payload.vibrationEnabled as CKRecordValue
        record["recurrenceData"] = payload.recurrence.flatMap(AnnualRecurrence.encode) as CKRecordValue?
        // Daily/weekly/monthly (1.0.7). A new field: must be deployed to the
        // production schema before release. Older apps ignore it.
        record["repeatRuleData"] = payload.recurrence.flatMap(AnnualRecurrence.encodeRepeat) as CKRecordValue?
        record["sequenceData"] = payload.sequence.flatMap(TimerSequenceWire.encode) as CKRecordValue?
        record["scheduledStartDate"] = payload.scheduledStartDate as CKRecordValue?
        record["updatedAt"] = payload.updatedAt as CKRecordValue?
        // Glass Room stage 9. A new field: must be deployed to the production schema
        // before release. A timing key: a floating celebration's `zone` describes
        // `endDate`, so the two always travel together.
        record["celebrationData"] = (payload.kind == .countdown && payload.sequence == nil
            ? payload.celebration.flatMap(Celebration.encode) : nil) as CKRecordValue?
    }

    static func makePayload(from record: CKRecord) -> TimerPayload? {
        guard let label = record["label"] as? String,
              let endDate = record["endDate"] as? Date,
              let duration = record["duration"] as? TimeInterval,
              let kindRaw = record["kind"] as? String else { return nil }
        var sequence: SequenceInfo?
        if let value = record["sequenceData"] {
            guard let data = value as? Data, let decoded = TimerSequenceWire.decode(data) else { return nil }
            sequence = decoded
        }
        var recurrence: AnnualRecurrence?
        if let value = record["recurrenceData"] {
            guard kindRaw == "countdown", sequence == nil, let data = value as? Data,
                  let decoded = AnnualRecurrence.decode(data) else { return nil }
            recurrence = decoded
        }
        if let value = record["repeatRuleData"] {
            guard kindRaw == "countdown", sequence == nil, recurrence == nil, let data = value as? Data,
                  let decoded = AnnualRecurrence.decodeRepeat(data) else { return nil }
            recurrence = decoded
        }
        guard duration.isFinite, duration > 0, duration <= 1_000_000_000_000,
              endDate.timeIntervalSince1970.isFinite, abs(endDate.timeIntervalSince1970) <= 253_402_300_799 else { return nil }
        let paused = record["pausedRemaining"] as? TimeInterval
        guard paused.map({ $0.isFinite && $0 >= 0 && $0 <= 1_000_000_000_000 }) ?? true else { return nil }
        var payload = TimerPayload(
            id: record.recordID.recordName,
            label: label,
            endDate: endDate,
            duration: duration,
            pausedRemaining: record["pausedRemaining"] as? TimeInterval,
            kind: TimerKind(rawValue: kindRaw) ?? .timer,
            // Absent on records written before the toggle -> alarm on.
            alarmEnabled: (record["alarmEnabled"] as? Bool) ?? true,
            // Absent on records written before the toggle -> vibration OFF, not on —
            // see TimerModel.swift's matching decode for why (vibration-on now also
            // means a full-screen AlarmKit takeover).
            vibrationEnabled: (record["vibrationEnabled"] as? Bool) ?? false,
            sequence: sequence,
            scheduledStartDate: sequence == nil ? nil : record["scheduledStartDate"] as? Date,
            updatedAt: record["updatedAt"] as? Date, recurrence: recurrence
        )
        // Lenient: an unreadable celebration leaves a plain countdown.
        if kindRaw == "countdown", sequence == nil {
            payload.celebration = (record["celebrationData"] as? Data).flatMap(Celebration.decode)
        }
        return payload.alignedToCurrentPhase().advancedSequence()
    }

    // MARK: - Attribution

    /// Writes this device's self-declared name (DisplayNameStore) and the action that
    /// triggered this write onto the record. Deliberately not a TimerPayload field — see
    /// DisplayNameStore.swift and CloudLink.swift for why cloud-only identity stays off
    /// the wire format shared with docs/t.html.
    static func applyAttribution(action: String, to record: CKRecord) {
        record["lastActorName"] = (DisplayNameStore.name ?? "Someone") as CKRecordValue
        record["lastAction"] = action as CKRecordValue
    }

    /// Reads back the attribution `applyAttribution` wrote, independent of building a
    /// TimerPayload. nil if the record predates this field (pre-Phase-2 timers).
    static func lastActor(from record: CKRecord) -> (name: String, action: String)? {
        guard let name = record["lastActorName"] as? String,
              let action = record["lastAction"] as? String else { return nil }
        return (name, action)
    }

    // MARK: - Participants & attribution (on-demand reads)

    /// Fetches this timer's current Timer record, if it has a CloudLink. Shared by
    /// fetchParticipantCount and fetchAttribution below so a caller wanting both (e.g. a
    /// detail view's .onAppear) only needs one round trip. Always calls back on main —
    /// every caller here feeds SwiftUI @State directly, unlike pushUp/pullChanges'
    /// background-queue callers, which hop to main themselves at their own call sites.
    private static func fetchRecord(for payload: TimerPayload, completion: @escaping (CKRecord?, CKDatabase) -> Void) {
        guard let link = CloudLinkStore.get(timerID: payload.id) else {
            DispatchQueue.main.async { completion(nil, container.privateCloudDatabase) }
            return
        }
        let scope: SyncScope = link.isOwner ? .owner : .participant
        let zoneID = CKRecordZone.ID(zoneName: link.zoneName, ownerName: link.zoneOwnerName)
        let recordID = CKRecord.ID(recordName: link.recordName, zoneID: zoneID)
        let database = scope.database
        database.fetch(withRecordID: recordID) { record, error in
            if let error { log("fetchRecord(\(payload.id)) failed: \(error)") }
            DispatchQueue.main.async { completion(record, database) }
        }
    }

    /// Number of people on this timer's CKShare (owner + everyone who has accepted the
    /// link), or nil if this timer has no CloudLink or the share can't be resolved.
    /// On-demand only — no polling, matches every other CloudKit call in this file.
    /// Calls back on main (see fetchRecord).
    static func fetchParticipantCount(for payload: TimerPayload, completion: @escaping (Int?) -> Void) {
        fetchRecord(for: payload) { record, database in
            guard let shareRecordID = record?.share?.recordID else { completion(nil); return }
            database.fetch(withRecordID: shareRecordID) { shareRecord, shareError in
                guard let share = shareRecord as? CKShare else {
                    if let shareError { log("fetchParticipantCount(\(payload.id)) share fetch failed: \(shareError)") }
                    DispatchQueue.main.async { completion(nil) }
                    return
                }
                // Owner + people who joined; unused invites aren't people yet.
                let joined = share.participants.filter { $0.role == .owner || $0.acceptanceStatus == .accepted }.count
                DispatchQueue.main.async { completion(joined) }
            }
        }
    }

    /// This timer's CKShare plus the container, for `UICloudSharingController` (Manage
    /// Sharing). Nil if the timer isn't shared or the share can't be fetched. Main queue.
    static func fetchShare(for payload: TimerPayload, completion: @escaping ((CKShare, CKContainer)?) -> Void) {
        fetchShareResult(for: payload) { result in
            if case .share(let share, let container) = result { completion((share, container)) } else { completion(nil) }
        }
    }

    enum ShareFetch {
        case share(CKShare, CKContainer)
        /// Not shared any more: no link, the record has no share, or the record, its zone
        /// or the share is gone.
        case gone
        /// iCloud didn't answer (offline, signed out, busy).
        case unreachable
    }

    /// An error that says the record, zone or share is gone, not that iCloud couldn't
    /// be reached. Pure.
    static func errorMeansGone(_ error: Error?) -> Bool {
        guard let code = (error as? CKError)?.code else { return false }
        return [.unknownItem, .zoneNotFound, .userDeletedZone].contains(code)
    }

    /// As `fetchShare`, telling a share that's gone from iCloud not answering, so the
    /// screen can say which (audit 2026-12-20). Calls back on main.
    static func fetchShareResult(for payload: TimerPayload, completion: @escaping (ShareFetch) -> Void) {
        guard let link = CloudLinkStore.get(timerID: payload.id) else {
            DispatchQueue.main.async { completion(.gone) }
            return
        }
        let scope: SyncScope = link.isOwner ? .owner : .participant
        let zoneID = CKRecordZone.ID(zoneName: link.zoneName, ownerName: link.zoneOwnerName)
        let database = scope.database
        database.fetch(withRecordID: CKRecord.ID(recordName: link.recordName, zoneID: zoneID)) { record, error in
            // Main queue on every path: the caller's SwiftUI state is written there (audit L3).
            guard let record else {
                if let error { log("fetchShare(\(payload.id)) record failed: \(error)") }
                DispatchQueue.main.async { completion(errorMeansGone(error) ? .gone : .unreachable) }
                return
            }
            guard let shareRecordID = record.share?.recordID else { DispatchQueue.main.async { completion(.gone) }; return }
            database.fetch(withRecordID: shareRecordID) { shareRecord, error in
                if let error { log("fetchShare(\(payload.id)) failed: \(error)") }
                DispatchQueue.main.async {
                    if let share = shareRecord as? CKShare { completion(.share(share, container)) }
                    else { completion(errorMeansGone(error) ? .gone : .unreachable) }
                }
            }
        }
    }

    /// After the owner stops sharing (or a participant removes themselves) in Manage
    /// Sharing: the timer stays on this device as a plain local timer. The owner's next
    /// Share creates a fresh record + share; a participant is marked as having left so
    /// later changes from the old share don't bring it back.
    static func didStopSharing(timerID: String) {
        if let link = CloudLinkStore.get(timerID: timerID) {
            if link.isOwner {
                if let stopped = link.shareRecordName { CloudLinkStore.rememberStoppedShare(stopped) }
                // Stopping sharing deletes only the CKShare; the Timer record stays in this
                // person's private zone. Keep the link, minus the share ("synced only", as
                // `dropShareIfGone` does): dropping it orphaned the record — with Sync with
                // iCloud on the next push re-uploaded against the existing record and was
                // refused every time, and a Delete here never removed it, so the person's
                // other devices kept the timer. The next invite attaches a new share to the
                // same record (`ShareInvites.createInvite`).
                CloudLinkStore.set(CloudLink(timerID: link.timerID, recordName: link.recordName, zoneName: link.zoneName,
                                             zoneOwnerName: link.zoneOwnerName, isOwner: true, shareRecordName: nil))
                CloudLinkStore.setShareURL(nil, timerID: timerID)
                CloudLinkStore.setShareViewOnly(false, timerID: timerID)
                ShareInviteMemoryStore.remove(timerID)
            } else {
                CloudLinkStore.remove(timerID: timerID)
                CloudLinkStore.markLeft(timerID: timerID)
                // Remove Me answers an unanswered offer of it (audit 2026-12-20 #6).
                UnansweredOffers.remove(timerID)
            }
        }
        DispatchQueue.main.async { NotificationCenter.default.post(name: sharingChanged, object: timerID) }
    }

    /// "Sam paused" — the record's `lastAction` is an English wire verb, so the whole
    /// phrase is translated, not the verb on its own. An unknown verb (a newer app)
    /// shows the name alone. Shared by the detail screen and the notification service
    /// extension's rewritten banner.
    static func attributionPhrase(name rawName: String, action: String) -> String {
        // A phone with no display name writes the English "Someone" on the record:
        // shown in this phone's language (audit sync F12).
        let name = rawName == "Someone" ? String(localized: "Someone") : rawName
        switch action {
        // Every verb a push carries has words: "nextYear" (a celebration's Next year)
        // and a Siri/Recents "started" read as a bare name (deeper audit P10).
        case "created", "started", "added": return String(localized: "\(name) created")
        case "paused": return String(localized: "\(name) paused")
        case "resumed": return String(localized: "\(name) resumed")
        case "extended": return String(localized: "\(name) extended")
        case "shortened": return String(localized: "\(name) took time off")
        case "repeated", "nextYear": return String(localized: "\(name) repeated")
        case "edited": return String(localized: "\(name) edited")
        case "advanced": return String(localized: "\(name) skipped ahead")
        case "cancelled", "stopped": return String(localized: "\(name) stopped")
        case "startedEarly": return String(localized: "\(name) started early")
        case "updated", "updatedFromLink": return String(localized: "\(name) updated")
        default: return name
        }
    }

    /// Who last touched this timer and what they did, or nil if there's no CloudLink or
    /// the record predates this field. On-demand only, same as fetchParticipantCount.
    /// Calls back on main (see fetchRecord).
    static func fetchAttribution(for payload: TimerPayload, completion: @escaping ((name: String, action: String)?) -> Void) {
        fetchRecord(for: payload) { record, _ in
            completion(record.flatMap(lastActor(from:)))
        }
    }

    /// Whether this iCloud account made the record's last change. CloudKit reports the
    /// current user as `__defaultOwner__` (CKCurrentUserDefaultName) in both the owner's
    /// zone and a share it joined, and anyone else by their user record name — read
    /// back on two phones (2026-12-17). nil when the record carries no modifier.
    static func changedByThisAccount(_ record: CKRecord) -> Bool? {
        record.lastModifiedUserRecordID.map { $0.recordName == CKCurrentUserDefaultName }
    }

    /// The notification service's read: who last changed the timer, and whether it was
    /// this account. A same display name no longer makes someone else's change quiet,
    /// and this account's own change is quiet even with no name set (audit sync F12).
    static func fetchLastChange(for payload: TimerPayload, completion: @escaping (_ actor: (name: String, action: String)?, _ byThisAccount: Bool) -> Void) {
        fetchRecord(for: payload) { record, _ in
            let actor = record.flatMap(lastActor(from:))
            let own = record.flatMap(changedByThisAccount) ?? (actor != nil && actor?.name == DisplayNameStore.name)
            completion(actor, own)
        }
    }

    // MARK: - Change tokens

    /// CKServerChangeToken is NSSecureCoding, not Codable — archived as Data into the
    /// same App Group suite TimerStore/CloudLinkStore already use.
    private static func zoneTokenKey(_ zoneID: CKRecordZone.ID) -> String {
        "zoneChangeToken.\(zoneID.ownerName).\(zoneID.zoneName)"
    }

    /// One file per token in the App Group (deeper audit, sync #7): another process's
    /// defaults can be read from a cache a moment old, so a pull there read back a token
    /// just cleared here (account change, Sync with iCloud on, a refused write) and saved
    /// it again at its commit, and nothing was refetched. A file read is always the
    /// latest write. Tokens an older build kept in defaults are read once, then moved.
    private static let tokenDirectory: URL? = FileManager.default
        .containerURL(forSecurityApplicationGroupIdentifier: "group.com.lokesh.sharedTimer")?
        .appendingPathComponent("ChangeTokens", isDirectory: true)

    private static func tokenFile(_ key: String) -> URL? {
        // Zone names and owner names are CloudKit identifiers; keep the file name safe.
        let safe = key.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "._-"))) ?? key
        return tokenDirectory?.appendingPathComponent(safe)
    }

    static func storedTokenKeys() -> [String] {
        let files = (tokenDirectory.flatMap { try? FileManager.default.contentsOfDirectory(atPath: $0.path) } ?? [])
            .compactMap { $0.removingPercentEncoding }
        let legacy = (groupDefaults?.dictionaryRepresentation().keys).map(Array.init) ?? []
        return Array(Set(files + legacy.filter { $0.hasPrefix("zoneChangeToken.") || $0.hasPrefix("dbChangeToken.") }))
    }

    private static func loadToken(key: String) -> CKServerChangeToken? {
        guard let data = storedTokenData(key: key) else { return nil }
        return try? NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: data)
    }

    /// The archived token: its file, else an older build's defaults value. An empty file
    /// is a clear and stops there: a stale defaults cache in another process could
    /// otherwise hand the cleared value back.
    static func storedTokenData(key: String) -> Data? {
        if let file = tokenFile(key), let stored = try? Data(contentsOf: file) {
            return stored.isEmpty ? nil : stored
        }
        return groupDefaults?.data(forKey: key)
    }

    private static func saveToken(_ token: CKServerChangeToken, key: String) {
        guard let data = try? NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: true),
              let dir = tokenDirectory, let file = tokenFile(key) else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard (try? data.write(to: file, options: .atomic)) != nil else { return }
        groupDefaults?.removeObject(forKey: key)
    }

    static func clearToken(key: String) {
        if let dir = tokenDirectory, let file = tokenFile(key) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? Data().write(to: file, options: .atomic)
        }
        groupDefaults?.removeObject(forKey: key)
    }

    /// Tests: the token stored for `key`, if any.
    static func hasStoredToken(key: String) -> Bool { loadToken(key: key) != nil }

    /// Bumped when tokens are cleared outside a pull (account change, turning sync on, a
    /// refused write): a pull already running saved its tokens back over the cleared
    /// ones at its commit, so nothing was refetched (audit 2026-12-19, Y6). A pull's own
    /// expired-token recovery doesn't bump it.
    /// In the App Group, like the tokens: a clear in Messages (a refused write) and a pull
    /// in the app are different processes, and a per-process count let the app's pull
    /// save its tokens back over Messages' clear (sync audit #10).
    /// A file, not defaults: another process's defaults can be read from a cache a
    /// moment old, and a file read is always the latest write.
    private static let tokenGenerationURL = FileManager.default
        .containerURL(forSecurityApplicationGroupIdentifier: "group.com.lokesh.sharedTimer")?
        .appendingPathComponent("tokenGeneration")
    static func currentTokenGeneration() -> Int {
        guard let url = tokenGenerationURL, let data = try? Data(contentsOf: url) else { return 0 }
        return Int(String(decoding: data, as: UTF8.self)) ?? 0
    }
    static func tokensClearedFromOutside() {
        guard let url = tokenGenerationURL else { return }
        try? Data(String(currentTokenGeneration() &+ 1).utf8).write(to: url, options: .atomic)
    }
    /// Held by a clear from outside a pull and by a pull's token commit, so neither
    /// lands inside the other (cross-check Y6), in any process.
    static let tokenWrites = AppGroupLock("TokenWrites")
    static func clearingTokensFromOutside(_ clear: () -> Void) {
        tokenWrites.withLock {
            tokensClearedFromOutside()
            clear()
        }
    }

    // MARK: - Logging

    /// Every failure path above logs through here instead of silently no-oping. This is
    /// the only diagnostic surface CloudKit failures have — Xcode's own console is the
    /// only place to see it, so when live sync doesn't work, filter the console on
    /// "CloudSync:" first.
    /// The unified log (Console, sysdiagnose), not only Xcode's console: an invite that
    /// failed on a production phone left nothing to read (audit 2026-12-19, S0). Ids and
    /// CloudKit errors only; it stays on the device.
    private static let logger = Logger(subsystem: "com.lokesh.sharedTimer", category: "CloudSync")
    static func log(_ message: String) {
        logger.notice("\(message, privacy: .public)")
    }
}
