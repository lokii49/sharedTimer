//
//  MessagesViewController.swift
//  sharedTimerMessages
//

import UIKit
import os
import Messages
import CloudKit
import SwiftUI

class MessagesViewController: MSMessagesAppViewController {

    private var hostingController: UIHostingController<AnyView>?
    /// Reset each time presentRunningView shows a timer — see stageAttributionText.
    private var hasStagedAttribution = false

    private var revertObserver: NSObjectProtocol?
    /// The bubble the person left (Delete, Remove, or New Timer from its view). Messages
    /// keeps `selectedMessage` set, so every reactivation (switching apps and back)
    /// rebuilt the running view from that bubble — saving and re-arming a timer just
    /// deleted here, re-joining a share just left, or wiping a half-filled form.
    private var leftMessageURL: URL?
    /// Timers deleted or removed from here: a bubble of one, or an accept that was
    /// still in flight, must not bring it back. In the App Group, not memory: iOS ends
    /// the extension often, and the still-selected bubble then re-saved the timer,
    /// re-armed it and re-joined the share (audit 2026-12-19, W3).
    /// Kept per bubble (its link), so a newer bubble of the same timer (an update, a
    /// Repeat) opens it again (cross-check N1).
    private let deletedHere = PersistedIDSet(key: "messagesDeletedHere.v1")
    /// Timers this session showed from the store. One that has left the store when
    /// Messages comes back was deleted elsewhere (the app, Siri, a remote delete): the
    /// still-selected bubble must not save its old snapshot back (it also re-joined a
    /// share the person had just left). An explicit bubble tap still re-adds it.
    private let shownStored = PersistedIDSet(key: "messagesShownStored.v1")
    /// A Delete / Remove from My Timers that can still be undone (owner's pick 4A, 5 s,
    /// like the app). The timer is already gone from this phone; for a share, the
    /// participant `pushDelete` waits until the window ends (`finishPendingRemoval`).
    private var pendingRemoval: RemovalSnapshot?
    /// The copy the app's AlarmKit alarm was armed for, kept when a change here moved
    /// its finish (and Messages took the alert over), for a revert that puts it back.
    private var alarmKitArmedFor: [String: TimerPayload] = [:]
    private var removalWork: DispatchWorkItem?
    /// The compose form's identity. Changed after a share is staged, so the next
    /// compose screen starts empty and reloads its lists — it used to keep the sent
    /// timer's name and length, and a second Start & Share made a second timer a few
    /// seconds later than the first (owner's report, 2026-12-09). Kept otherwise, so
    /// a half-filled form survives switching apps.
    private var composeGeneration = UUID()
    private var showingCompose = false

    deinit {
        if let revertObserver { NotificationCenter.default.removeObserver(revertObserver) }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        // Someone joined, left or asked to join one of this person's own shares.
        CloudSyncController.ownerShareChanged = { ShareInvites.ownerShareChanged($0) }
        // CloudKit refused a change made here (the share became view only) and put the
        // server's copy back in the store: move this extension's alert and Live
        // Activity to it too, as `persist` would.
        revertObserver = NotificationCenter.default.addObserver(forName: CloudSyncController.revertedToServer, object: nil, queue: .main) { [weak self] note in
            guard let payload = note.object as? TimerPayload else { return }
            // Reminders were re-planned for the refused change.
            TimerReminders.sync(payload)
            NotificationScheduler.cancel(id: payload.id)
            // Back to the copy the app's alarm still rings for: it covers it again, and
            // a notification (and card) from here would ring beside it.
            if !TimerStore.isAlarmKitArmed(id: payload.id),
               TimerStore.revertRestoresAlarmKitArmed(armedFor: self?.alarmKitArmedFor[payload.id], reverted: payload) {
                TimerStore.setAlarmKitArmed(id: payload.id, true)
                LiveActivityController.end(id: payload.id)
            }
            self?.alarmKitArmedFor[payload.id] = nil
            guard !TimerStore.isAlarmKitArmed(id: payload.id) else { return }
            if payload.isPaused || payload.isExpired {
                LiveActivityController.update(for: payload)
            } else {
                NotificationScheduler.scheduleAlert(for: payload)
                LiveActivityController.start(for: payload)
            }
        }
        // Horizon is dark-first; Messages.app owns this extension's trait environment,
        // so the dark trait has to be forced on the controller itself for UIKit-hosted
        // SwiftUI colors to resolve against the dark room.
        overrideUserInterfaceStyle = .dark
        // Fire-and-forget, opportunistic: ensures share-time later is a single round
        // trip (record+share save) instead of two (zone create, then record+share save).
        CloudSyncController.ensureZoneExists { _ in }
        presentComposeView()
    }

    override func willBecomeActive(with conversation: MSConversation) {
        #if DEBUG
        Self.debugLog("willBecomeActive selected=\(conversation.selectedMessage.flatMap { TimerPayload.from(url: $0.url)?.id.prefix(8) } ?? "nil") session=\(conversation.selectedMessage?.session.map { "\($0.hash)|\($0)" } ?? "nil")")
        #endif
        presentView(for: conversation)
        // A change that failed to send (offline, iCloud busy), here or in the app, goes
        // now rather than waiting for the app's list to open (sync audit #3).
        CloudSyncController.retryOwedPushes()
        // The compose screen's lists (running timers, saved sequences) were loaded once;
        // a timer started in the app since then was missing, inviting a second copy.
        NotificationCenter.default.post(name: TimerRunningView.storeChange, object: nil)
        if presentationStyle == .compact {
            requestPresentationStyle(.expanded)
        }
    }

    /// Messages backgrounded or switched away: the foreground loops can't keep running,
    /// so stop them rather than leave `isPlaying` and the Stop button stale.
    override func willResignActive(with conversation: MSConversation) {
        super.willResignActive(with: conversation)
        // The extension may not live to the end of the Undo window.
        finishPendingRemoval()
        AlarmPlayer.shared.stop()
        VibrationPlayer.shared.stop()
    }

    /// An incoming message doesn't change what the person is looking at — it used to
    /// rebuild the view from the selected bubble (losing a half-filled form). Just let an
    /// open timer view pick up any stored change.
    override func didReceive(_ message: MSMessage, conversation: MSConversation) {
        NotificationCenter.default.post(name: TimerRunningView.storeChange, object: nil)
    }

    /// The person tapped another bubble while the extension is open (expanded or
    /// compact): show that one — an explicit choice, so even one left earlier.
    #if DEBUG
    /// M11: whether a re-share continued the bubble's MSSession. Read from the App Group
    /// (`debugMessagesLog`) with `devicectl … copy from --domain-type appGroupDataContainer`.
    static func debugLog(_ line: String) {
        let defaults = UserDefaults(suiteName: "group.com.lokesh.sharedTimer")
        var log = defaults?.stringArray(forKey: "debugMessagesLog") ?? []
        log.append("\(Date().formatted(date: .omitted, time: .standard)) \(line)")
        defaults?.set(Array(log.suffix(40)), forKey: "debugMessagesLog")
    }

    #endif

    /// Sent: its invite is the person's now, never cancelled as an unsent bubble's.
    override func didStartSending(_ message: MSMessage, conversation: MSConversation) {
        #if DEBUG
        Self.debugLog("didStartSending session=\(message.session.map { "\($0.hash)|\($0)" } ?? "nil") timer=\(TimerPayload.from(url: message.url)?.id.prefix(8) ?? "nil")")
        #endif
        if let share = Self.shareLink(in: message) { StagedInvites.forget(link: share) }
    }

    private static func shareLink(in message: MSMessage) -> String? {
        message.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "ckshare" }?.value }
    }

    /// Invites made for a bubble, by their link, until it's sent or taken back. In the
    /// App Group (a day): Messages can end and restart the extension between staging a
    /// bubble and the person deleting it.
    private enum StagedInvites {
        private static let key = "stagedInvites.v1"
        private static var defaults: UserDefaults? { UserDefaults(suiteName: "group.com.lokesh.sharedTimer") }
        static func note(link: String, timerID: String, participantID: String, now: Date = Date()) {
            var all = (defaults?.dictionary(forKey: key) as? [String: [String: Any]]) ?? [:]
            all = all.filter { now.timeIntervalSince1970 - (($0.value["at"] as? Double) ?? 0) < 86_400 }
            all[link] = ["timer": timerID, "participant": participantID, "at": now.timeIntervalSince1970]
            defaults?.set(all, forKey: key)
        }
        static func take(link: String) -> (timerID: String, participantID: String)? {
            var all = (defaults?.dictionary(forKey: key) as? [String: [String: Any]]) ?? [:]
            guard let entry = all.removeValue(forKey: link),
                  let timer = entry["timer"] as? String, let participant = entry["participant"] as? String else { return nil }
            defaults?.set(all, forKey: key)
            return (timer, participant)
        }
        static func forget(link: String) {
            var all = (defaults?.dictionary(forKey: key) as? [String: [String: Any]]) ?? [:]
            guard all.removeValue(forKey: link) != nil else { return }
            defaults?.set(all, forKey: key)
        }
    }

    /// The person deleted a staged bubble instead of sending it: an invite it carried
    /// would sit unopened in People with a working link nobody has (sharing audit #7).
    /// A plain text link reports nothing either way (Messages' limit).
    override func didCancelSending(_ message: MSMessage, conversation: MSConversation) {
        guard let share = Self.shareLink(in: message),
              let invite = StagedInvites.take(link: share),
              let payload = TimerStore.loadAll().first(where: { $0.id == invite.timerID }) else { return }
        ShareInvites.abandonInvite(invite.participantID, of: payload)
        Task { _ = await ShareInvites.withdraw(invite.participantID, from: payload) }
    }

    override func didSelect(_ message: MSMessage, conversation: MSConversation) {
        #if DEBUG
        Self.debugLog("didSelect message=\(TimerPayload.from(url: message.url)?.id.prefix(8) ?? "nil") conversationSelected=\(conversation.selectedMessage.flatMap { TimerPayload.from(url: $0.url)?.id.prefix(8) } ?? "nil")")
        #endif
        // Another bubble of the timer just removed, inside its Undo window: that's Undo
        // (the removed copy, with its link, tags and alarms), not the bubble's older
        // snapshot (owner's call, #10).
        // Then the bubble is opened as any other: a newer plain link than the restored
        // copy is adopted by presentView's usual rule (a linked timer stays with sync).
        if let id = TimerPayload.from(url: message.url)?.id, pendingRemoval?.payload.id == id {
            undoRemoval(presenting: false)
        }
        finishPendingRemoval()
        leftMessageURL = nil
        if let id = TimerPayload.from(url: message.url)?.id {
            deletedHere.remove(id)
            shownStored.remove(id)
        }
        presentView(for: conversation)
    }

    private func presentView(for conversation: MSConversation) {
        // Known only for the bubble whose peek read it (#9); this one's peek sets it again.
        CloudSyncController.ownerSharingChecked = false
        if let url = conversation.selectedMessage?.url, url == leftMessageURL {
            return presentComposeView()
        }
        if let payload = TimerPayload.from(url: conversation.selectedMessage?.url) {
            // Deleted or removed here earlier this session: don't save it back.
            let bubble = conversation.selectedMessage?.url
            if deletedHere.contains(payload.id, bubble: bubble) && !TimerStore.loadAll().contains(where: { $0.id == payload.id }) {
                return presentComposeView()
            }
            let existing = TimerStore.loadAll().first { $0.id == payload.id }
            if existing == nil && shownStored.contains(payload.id, bubble: bubble) {
                deletedHere.insert(payload.id, bubble: bubble)
                return presentComposeView()
            }
            shownStored.insert(payload.id, bubble: bubble)
            // A newer re-shared plain link updates the copy we have (CloudKit-linked
            // timers stay with sync) — same rule as the main app's handleIncoming.
            let adoptLink = existing.map { CloudLinkStore.get(timerID: payload.id) == nil && $0.shouldAdopt(payload) } ?? false
            var stored = (adoptLink ? payload : (existing ?? payload)).advancedSequence()
            // Only over the copy just read: the app (or a pull) may have stored a newer
            // one in between, which this save put back to the older copy (deeper audit
            // S2). Then the newer stored copy is the one shown.
            if !TimerStore.save(stored, ifStillMatching: existing?.advancedSequence()),
               let newer = TimerStore.loadAll().first(where: { $0.id == payload.id }) {
                stored = newer.advancedSequence()
            }
            // Every save and delete here tells the app (Split View, slide-over), or a tap
            // there pushed its old copy back (Y10, cross-check).
            CloudSyncController.postStoreChangedAcrossProcesses()
            // An adopted link that moves the finish: the app's AlarmKit alarm no longer
            // covers it and the reminders were planned for the old one (persist's rule,
            // 1.0.14 C5 #4).
            if adoptLink, TimerStore.finishMoved(from: existing?.advancedSequence(), to: stored) {
                TimerStore.setAlarmKitArmed(id: stored.id, false)
                TimerReminders.sync(stored)
            }
            // Opening the bubble only (re-)arms when the main app isn't already
            // handling this id through AlarmKit — otherwise this would stack a
            // notification + custom Live Activity on top of AlarmKit's own alert and
            // Live Activity (see TimerStore.isAlarmKitArmed). Mutations made here
            // (`persist`) still arm unconditionally: the extension can't reach AlarmKit
            // to move that alarm, so its own notification is the only alert guaranteed
            // to match the new state until the main app next reconciles.
            // An adopted newer link changes the timing, which the main app's AlarmKit
            // alarm doesn't know yet — arm our own alert like any Messages mutation.
            if adoptLink || !TimerStore.isAlarmKitArmed(id: stored.id) {
                NotificationScheduler.cancel(id: stored.id)
                NotificationScheduler.scheduleAlert(for: stored)
                // Paused: update an existing card, never request one (a paused card has
                // no stale date and would stay forever) — as every other path here does.
                // A timer already on this phone (Messages reopened, its bubble still
                // selected) only updates its card: requesting one brought back a card
                // the person had swiped away, every time — the app never does that.
                if stored.isPaused || (existing != nil && !adoptLink) { LiveActivityController.update(for: stored) }
                else { LiveActivityController.start(for: stored) }
            }
            presentRunningView(payload: stored)
            acceptShareIfNeeded(from: conversation.selectedMessage?.url, localPayloadID: stored.id, wasNew: existing == nil)
            if CloudLinkStore.get(timerID: stored.id) != nil {
                // Peek: Messages can't move AlarmKit, so it must not consume these changes
                // (tokens, link drops) — the main app's own pull has to see them too, or a
                // deletion/pause here left its alarm ringing (or paused on the Lock Screen)
                // forever.
                // Only copies that changed (projected, like the pulled ones), and a card is
                // requested only for a timer new to this phone or whose finish moved: a peek
                // returns every record
                // changed since the app's last pull, so acting on all of them brought back
                // cards people had swiped away (1.0.14 C5 #1).
                let prior = Dictionary(TimerStore.loadAll().map { ($0.id, $0.advancedSequence()) }, uniquingKeysWith: { first, _ in first })
                CloudSyncController.pullChanges(peek: true, forMessages: true) { updated, deletedIDs in
                    // Saved only over the copy read before the peek (Y2).
                    let changes = CloudSyncController.pulledChanges(updated, prior: prior)
                        .filter { TimerStore.save($0.payload, ifStillMatching: prior[$0.payload.id]) }
                    for change in changes {
                        let payload = change.payload
                        // A paused or stopped timer's reminders must not fire (as in the
                        // notification service).
                        if payload.isPaused || payload.isExpired { NotificationScheduler.cancelReminders(id: payload.id) }
                        // Extended or resumed elsewhere: the heads-ups were planned for the
                        // old finish (audit W4).
                        else if TimerStore.finishMoved(from: prior[payload.id], to: payload) { TimerReminders.sync(payload) }
                        if !TimerStore.isAlarmKitArmed(id: payload.id) {
                            NotificationScheduler.scheduleAlert(for: payload)
                            if payload.isPaused || !change.requestsCard { LiveActivityController.update(for: payload) }
                            else { LiveActivityController.start(for: payload) }
                        }
                    }
                    guard !changes.isEmpty || !deletedIDs.isEmpty else { return }
                    // Told by the app at its next open (E4): after these deletions its own
                    // pull finds nothing left to tell.
                    CloudSyncController.noteGoneShares(deletedIDs: deletedIDs)
                    for id in deletedIDs {
                        TimerStore.delete(id: id)
                        NotificationScheduler.cancel(id: id)
                        TimerReminders.cancel(id: id)
                        LiveActivityController.end(id: id)
                    }
                    // After the deletions, so the app never reloads a timer about to go (Y10).
                    CloudSyncController.postStoreChangedAcrossProcesses()
                    NotificationCenter.default.post(name: TimerRunningView.storeChange, object: nil)
                }
            }
        } else {
            presentComposeView()
        }
    }

    /// Closes the Phase-1 gap: a recipient who only ever opens this extension (never the
    /// main app's onOpenURL) previously never got a CloudLink, so pushUp/pushDelete
    /// silently no-op'd for them forever — see CloudSyncController.acceptShare, already
    /// present in this target but never called until now. Mirrors
    /// ContentView.handleIncoming. Guarded on CloudLinkStore so it only runs once —
    /// presentView fires on every willBecomeActive/didReceive. This is a receive-path
    /// write, so it goes through TimerStore/NotificationScheduler/LiveActivityController
    /// directly rather than persist(_:action:) — never pushUp here, which would echo the
    /// remote state straight back to the server (see CloudSyncController's own invariant).
    private func acceptShareIfNeeded(from url: URL?, localPayloadID: String, wasNew: Bool = false) {
        guard CloudLinkStore.get(timerID: localPayloadID) == nil,
              let url,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let shareString = components.queryItems?.first(where: { $0.name == "ckshare" })?.value,
              let shareURL = URL(string: shareString) else { return }

        // Opening the bubble is an explicit open: it answers the app's remembered offer of
        // this timer, which (declined there earlier) otherwise later left the share and
        // removed the copy kept here (fresh audit 2026-12-20, #1).
        UnansweredOffers.remove(localPayloadID)
        // No private-copy upload (Sync with iCloud) while this accept is in flight.
        CloudLinkStore.setAcceptInFlight(timerID: localPayloadID, true)
        let acceptStarted = Date()
        let askedToJoin = OSAllocatedUnfairLock(initialState: false)
        let mayRetry = OSAllocatedUnfairLock(initialState: false)
        let followed = OSAllocatedUnfairLock(initialState: false)
        let gone = OSAllocatedUnfairLock(initialState: false)
        CloudSyncController.acceptShare(from: shareURL, needsRequest: { [weak self] request in
            askedToJoin.withLock { $0 = true }
            DispatchQueue.main.async { self?.offerAccessRequest(request, timerID: localPayloadID, removeCopy: wasNew) }
        }, failed: { retryable in mayRetry.withLock { $0 = retryable } },
           followedElsewhere: { followed.withLock { $0 = true } },
           shareGone: { gone.withLock { $0 = true } }) { [weak self] authoritative in
            CloudLinkStore.setAcceptInFlight(timerID: localPayloadID, false)
            guard let authoritative else {
                // Couldn't join (offline), as in the app: the link is kept and the app
                // tries it again at its next foreground. Never pushed meanwhile: with
                // Sync with iCloud on that uploaded the copy as this person's own timer,
                // which then could never join (cross-check M6). Asked to join instead:
                // nothing to retry.
                DispatchQueue.main.async {
                    guard CloudLinkStore.get(timerID: localPayloadID) == nil,
                          TimerStore.loadAll().contains(where: { $0.id == localPayloadID }) else { return }
                    // Asked to join, or a share that's gone: nothing to retry.
                    let asked = askedToJoin.withLock { $0 }
                    let retry = !asked && mayRetry.withLock { $0 }
                    CloudLinkStore.setAcceptRetry(timerID: localPayloadID, link: retry ? url : nil)
                    guard !asked else { return }
                    // Said on the timer, not only kept quiet: the copy looked like the
                    // shared timer (deeper audit P2, P6, P7).
                    let note: (String) -> Void = { text in
                        NotificationCenter.default.post(name: TimerRunningView.joinNote, object: localPayloadID, userInfo: ["text": text])
                    }
                    if !retry {
                        note(followed.withLock { $0 }
                            ? String(localized: "This timer is already on this phone, so this link can't join it.")
                            : gone.withLock { $0 }
                            ? String(localized: "This timer is no longer shared. This is your own copy.")
                            : String(localized: "This shared timer couldn't be joined. This is your own copy."))
                        return
                    }
                    Task { @MainActor in
                        if await ShareInvites.iCloudProblem() == .noAccount {
                            note(String(localized: "Sign in to iCloud to join this shared timer. Until then, this is your own copy."))
                        } else {
                            note(String(localized: "Couldn't reach iCloud. This is your own copy until Timer joins it."))
                        }
                    }
                }
                return
            }
            CloudLinkStore.setAcceptRetry(timerID: localPayloadID, link: nil)
            // Joined (or removed) here: the app's Add sheet for this invite is answered,
            // whichever branch below runs.
            UnansweredOffers.remove(authoritative.id)
            DispatchQueue.main.async {
                // Removed here while the accept was in flight (there was no link yet, so
                // the removal couldn't leave the share): leave it now instead of
                // bringing the timer back.
                // Only a removal still in effect: one from an older bubble days ago also
                // matched, and a newer bubble's join left the share again at once (sync
                // audit #1). A removal takes the timer off this phone at once.
                if self?.deletedHere.containsAny(authoritative.id) == true,
                   !TimerStore.loadAll().contains(where: { $0.id == authoritative.id }) {
                    // This person's own record (their bubble opened where it had no link
                    // yet): forget the link only. Deleting it would delete a shared timer
                    // for everyone, unconfirmed (removal audit #1; the app's rule).
                    if let link = CloudLinkStore.get(timerID: authoritative.id), link.isOwner {
                        CloudLinkStore.remove(timerID: authoritative.id)
                        CloudSyncController.SyncBase.remove(timerID: authoritative.id)
                        if self?.pendingRemoval?.payload.id == authoritative.id {
                            self?.finishPendingRemoval(refreshingCompose: true)
                        }
                        return
                    }
                    // Inside its Undo window: the removal is final now (Undo would bring
                    // back an unlinked copy), so the toast goes too (owner's call, #5).
                    if self?.pendingRemoval?.payload.id == authoritative.id {
                        self?.finishPendingRemoval(refreshingCompose: true)
                    } else {
                        CloudSyncController.pushDelete(id: authoritative.id)
                    }
                    return
                }
                // A pause/extend made while the accept was in flight couldn't push (no
                // CloudLink yet) and is newer than the record — keep it and push it now.
                // A change from before the accept (a private copy) loses to the shared
                // timer (owner's call, #2).
                if let local = TimerStore.loadAll().first(where: { $0.id == authoritative.id }),
                   local.keepsChangeMadeDuringAccept(over: authoritative, acceptStarted: acceptStarted, wasOnShare: false) {
                    CloudSyncController.pushUp(local, action: "updated")
                    return
                }
                TimerStore.save(authoritative)
                CloudSyncController.postStoreChangedAcrossProcesses()
                NotificationCenter.default.post(name: TimerRunningView.storeChange, object: nil)
                guard !TimerStore.isAlarmKitArmed(id: authoritative.id) else { return }
                NotificationScheduler.cancel(id: authoritative.id)
                if authoritative.isPaused {
                    LiveActivityController.update(for: authoritative)
                } else {
                    NotificationScheduler.scheduleAlert(for: authoritative)
                    LiveActivityController.start(for: authoritative)
                }
            }
        }
    }

    /// Set while presenting the compose view after an Undo found the timer deleted by its
    /// owner (F11); the view shows the note for a few seconds.
    private var ownerDeletedLabel: String?
    private var deletedOnOtherDevice = false

    private func presentComposeView() {
        showingCompose = true
        let root = AnyView(TimerComposeView(removed: pendingRemoval?.payload, removedLeavesShare: pendingRemoval?.leavesShare ?? false,
                                            ownerDeletedLabel: ownerDeletedLabel, deletedOnOtherDevice: deletedOnOtherDevice, onUndo: { [weak self] in
            self?.undoRemoval()
        }, otherPeople: max(1, activeConversation?.remoteParticipantIdentifiers.count ?? 1)) { [weak self] payload, mode, isExisting, access in
            self?.send(payload: payload, mode: mode, isExisting: isExisting, access: access)
        }.id(composeGeneration))
        presentRoot(root)
    }

    /// Delete / Remove from My Timers: everything on this phone goes now; Delete for
    /// Everyone (already confirmed) also reaches everyone now and has no Undo.
    private func remove(_ deleted: TimerPayload) {
        finishPendingRemoval()
        // Removed here: the app doesn't offer it again.
        UnansweredOffers.remove(deleted.id)
        let link = CloudLinkStore.get(timerID: deleted.id)
        let snapshot = RemovalSnapshot(payload: TimerStore.loadAll().first { $0.id == deleted.id } ?? deleted,
                                       readOnly: TimerStore.isReadOnly(id: deleted.id),
                                       alarmKitArmed: TimerStore.isAlarmKitArmed(id: deleted.id),
                                       reminders: TimerReminders.get(deleted.id),
                                       finishAcknowledged: TimerStore.isFinishAcknowledged(id: deleted.id),
                                       seenEnd: TimerStore.celebrationSeenEnd(id: deleted.id))
        deletedHere.insert(deleted.id, bubble: activeConversation?.selectedMessage?.url)
        leftMessageURL = activeConversation?.selectedMessage?.url
        // Marked before the delete is seen elsewhere: the app in front (iPad Split View)
        // tore the alarm down at once for a removal it didn't know Undo still covered
        // (re-audit, sync #4).
        if !(link?.isOwner == true && link?.isShared == true) { CloudLinkStore.setUndoPending(timerID: deleted.id, true) }
        TimerStore.delete(id: deleted.id)
        CloudSyncController.postStoreChangedAcrossProcesses()
        NotificationScheduler.cancel(id: deleted.id)
        TimerReminders.cancel(id: deleted.id)
        LiveActivityController.end(id: deleted.id)
        if let link, link.isOwner, link.isShared {
            CloudSyncController.pushDelete(id: deleted.id)
        } else {
            var snapshot = snapshot
            snapshot.leavesShare = link.map { !$0.isOwner } ?? false
            snapshot.hadLink = link != nil
            // A share stays joined while Undo is offered, marked left so a pull in the
            // meantime doesn't bring it back (as in the app).
            if link != nil {
                CloudLinkStore.markLeft(timerID: deleted.id)
            }
            // Every removal, linked or not: the app's prune keeps this timer's tags, note
            // and photo while Undo is offered (removal audit #4).
            CloudLinkStore.setUndoPending(timerID: deleted.id, true)
            pendingRemoval = snapshot
            let work = DispatchWorkItem { [weak self] in self?.finishPendingRemoval() }
            removalWork = work
            UndoWindow.announce(String(localized: "Removed “\(deleted.label)”"))
            DispatchQueue.main.asyncAfter(deadline: .now() + UndoWindow.seconds, execute: work)
        }
        presentComposeView()
    }

    /// The Undo window ended (or something else needs a settled state): a participant
    /// leaves the share for good (`pushDelete` drops the link, never the record); a
    /// local timer has nothing left to do.
    /// `refreshingCompose`: the compose screen is redrawn without its Undo toast, for a
    /// removal made final early while the toast still shows (#5).
    private func finishPendingRemoval(refreshingCompose: Bool = false) {
        removalWork?.cancel()
        removalWork = nil
        guard let removed = pendingRemoval else { return }
        pendingRemoval = nil
        CloudLinkStore.setUndoPending(timerID: removed.payload.id, false)
        CloudSyncController.pushDelete(id: removed.payload.id)
        if refreshingCompose && showingCompose { presentComposeView() }
    }

    /// `presenting: false`: a bubble tap presents the bubble itself afterwards (#10).
    private func undoRemoval(presenting: Bool = true) {
        removalWork?.cancel()
        removalWork = nil
        guard let removed = pendingRemoval else { return }
        pendingRemoval = nil
        // The app's next pull reports any change skipped meanwhile (tokens held).
        CloudLinkStore.setUndoPending(timerID: removed.payload.id, false)
        // Deleted by its owner during the Undo window (F11): say so, restore nothing.
        if CloudLinkStore.undoFindsShareGone(leftShare: removed.leavesShare, linkNow: CloudLinkStore.get(timerID: removed.payload.id), hadLink: removed.hadLink) {
            // A bubble tap (`presenting: false`) opens that bubble next, as for any
            // timer no longer here.
            if presenting {
                ownerDeletedLabel = removed.payload.label
                deletedOnOtherDevice = !removed.leavesShare
                presentComposeView()
                ownerDeletedLabel = nil
                deletedOnOtherDevice = false
            }
            return
        }
        let restored = removed.payload.advancedSequence()
        CloudLinkStore.clearLeft(timerID: restored.id)
        // A Stop belongs to one finish: not to a later one the advance moved to.
        TimerStore.restore(restored, finishAcknowledged: removed.finishAcknowledged
                           && !TimerStore.finishMoved(from: removed.payload, to: restored))
        if let seen = removed.seenEnd { TimerStore.markCelebrationSeen(id: restored.id, end: seen) }
        CloudSyncController.postStoreChangedAcrossProcesses()
        // `TimerStore.delete` cleared both flags: a view-only share must stay view only,
        // and a timer the app arms through AlarmKit (an alarm Messages never cancelled)
        // must not get a second alert from here.
        if removed.readOnly { TimerStore.setReadOnly(id: restored.id, true) }
        if removed.alarmKitArmed {
            TimerStore.setAlarmKitArmed(id: restored.id, true)
        } else if restored.isPaused || restored.isExpired {
            LiveActivityController.update(for: restored)
        } else {
            NotificationScheduler.scheduleAlert(for: restored)
            LiveActivityController.start(for: restored)
        }
        TimerReminders.set(removed.reminders, for: restored.id)
        TimerReminders.sync(restored)
        deletedHere.remove(restored.id)
        leftMessageURL = nil
        if CloudLinkStore.get(timerID: restored.id) != nil {
            CloudSyncController.refreshPermissions(for: [restored.id]) {
                // On main: the open view's observer writes SwiftUI state.
                DispatchQueue.main.async { NotificationCenter.default.post(name: TimerRunningView.storeChange, object: nil) }
            }
        }
        if presenting { presentRunningView(payload: restored) }
    }

    private func presentRunningView(payload: TimerPayload) {
        showingCompose = false
        hasStagedAttribution = false
        let root = AnyView(TimerRunningView(
            payload: payload,
            onNewTimer: { [weak self] in
                #if DEBUG
                Self.debugLog("newTimer selected=\(self?.activeConversation?.selectedMessage.flatMap { TimerPayload.from(url: $0.url)?.id.prefix(8) } ?? "nil")")
                #endif
                self?.leftMessageURL = self?.activeConversation?.selectedMessage?.url
                self?.presentComposeView()
            },
            onUpdate: { [weak self] updated, action in
                self?.persist(updated, action: action)
            },
            onDelete: { [weak self] deleted in
                self?.remove(deleted)
            },
            onSendUpdate: { [weak self] current in
                // A shared timer's link, or (never shared) an updated copy: `createShare`
                // only reuses shares, so no invite or share is made here. Making a timer
                // live, with rights, is "Share a running timer" (owner's call, 2026-12-10).
                self?.send(payload: current, mode: .appCard, isExisting: true)
            }
        ).id(payload.url().absoluteString))
        presentRoot(root)
    }

    private func persist(_ viewCopy: TimerPayload, action: String) {
        var payload = viewCopy
        // View-only share: only the clock-driven phase advance may be stored.
        guard action == "sequenceAdvanced" || !TimerStore.isReadOnly(id: payload.id) else { return }
        // An edit that leaves the finish where it was (a rename, a toggle) on a timer the
        // app arms through AlarmKit: that alarm still rings at the right time, so a
        // notification and card from here would only double it until the app re-arms.
        let prior = TimerStore.loadAll().first { $0.id == payload.id }
        // The clock's phase advance saves the view's copy, which re-reads the store only
        // every 2 s: a pause (Live Activity, Siri, a friend's via the notification
        // service) stored just before the boundary was overwritten, and a notification
        // armed at the old end. Advance the stored copy instead; the view's own 2 s check
        // then shows it. (No storeChange post: its reload stops the phase alert that
        // just started.) Gone from the store = deleted elsewhere: don't revive it.
        if action == "sequenceAdvanced" {
            guard let prior else { return }
            if payload.hasOutsideChange(prior) { payload = prior.advancedSequence() }
        }
        let appAlarmStillRight = action == "edited" && TimerStore.isAlarmKitArmed(id: payload.id)
            && !TimerStore.finishMoved(from: prior, to: payload)
        TimerStore.save(payload)
        // Reserved with the save, as the app's changes are: the arming below takes a
        // moment, and an app pull in it stored the older server copy over this change
        // (sync audit #8).
        let push = action != "sequenceAdvanced" ? CloudSyncController.reservePush(payload, action: action) : nil
        // Timer in front (Split View on iPad, a slide-over) kept its old copy and a tap
        // there pushed it back over this change (audit 2026-12-19, Y10).
        CloudSyncController.postStoreChangedAcrossProcesses()
        // Moved here (pause, extend, repeat…): the app's AlarmKit alarm still rings at the
        // old finish until the app re-arms it (no AlarmKit in extensions), so it no longer
        // covers this one — Messages' own notification and in-view alarm must.
        if action != "sequenceAdvanced", TimerStore.isAlarmKitArmed(id: payload.id), TimerStore.finishMoved(from: prior, to: payload) {
            TimerStore.setAlarmKitArmed(id: payload.id, false)
            if let prior { alarmKitArmedFor[payload.id] = prior }
        }
        // Reminders were planned for the old finish: re-plan them for the new one (none
        // while paused). The app re-plans them too when it next arms this timer.
        if action != "sequenceAdvanced" { TimerReminders.sync(payload) }
        if !appAlarmStillRight && (action != "sequenceAdvanced" || !TimerStore.isAlarmKitArmed(id: payload.id)) {
            NotificationScheduler.cancel(id: payload.id)
            if payload.isPaused {
                LiveActivityController.update(for: payload)
            } else {
                NotificationScheduler.scheduleAlert(for: payload)
                LiveActivityController.start(for: payload)
            }
        }
        if let push {
            push.open()
            stageAttributionText(for: payload, action: action)
        }
    }

    /// Stages — never sends — a one-line "Sam paused Pasta — 5:22 left" into the
    /// conversation's input field for a local pause/resume/extend on a shared timer. An
    /// extension can only fill the input, never post on its own; the person still has to
    /// tap send. Only the first mutation per presentation stages anything — insertText
    /// replaces the field's content each call, so repeated taps would otherwise stomp on
    /// whatever the person already typed in response. No-ops when there's no active
    /// conversation (e.g. torn down mid-flight) or the timer isn't cloud-linked, matching
    /// every other CloudKit-absence no-op here.
    private func stageAttributionText(for payload: TimerPayload, action: String) {
        guard !hasStagedAttribution,
              let conversation = activeConversation,
              CloudLinkStore.get(timerID: payload.id)?.isShared == true else { return }
        hasStagedAttribution = true
        let name = DisplayNameStore.name ?? String(localized: "Someone")
        // The wire verb is English ("paused"); translate the whole phrase per verb, as
        // the detail screen does — never interpolate the verb itself.
        let phrase = CloudSyncController.attributionPhrase(name: name, action: action)
        let remaining = TimeFormat.display(payload.remaining)
        conversation.insertText(String(localized: "\(phrase) \(payload.label) — \(remaining) left")) { error in
            if let error {
                print("SharedTimer insertText (attribution) error: \(error)")
            }
        }
    }

    private func presentRoot(_ root: AnyView) {
        if let hosting = hostingController {
            hosting.rootView = root
        } else {
            let hosting = UIHostingController(rootView: root)
            addChild(hosting)
            hosting.view.backgroundColor = UIColor(Sky.room)
            hosting.view.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(hosting.view)
            NSLayoutConstraint.activate([
                hosting.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                hosting.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                hosting.view.topAnchor.constraint(equalTo: view.topAnchor),
                hosting.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
            ])
            hosting.didMove(toParent: self)
            hostingController = hosting
        }
    }

    /// The local timer starts unconditionally first — sharing always works locally even
    /// if the cloud call fails or times out. `CloudSyncController.createShare` has its
    /// own internal ~4s timeout and always calls back with either a share URL or nil;
    /// nil means "send exactly today's plain link," which is what makes the added
    /// network dependency safe rather than a regression.
    private func send(payload picked: TimerPayload, mode: TimerShareMode, isExisting: Bool,
                      access: CloudSyncController.ShareAccess? = nil) {
        // A second tap while the share is being prepared (up to ~4s) created a second
        // timer, share and bubble.
        guard let conversation = activeConversation, !isSending else {
            // The compose view set this new timer's reminder choices before the tap was
            // refused: drop them, the timer is never made (holes L4).
            if !isExisting, !TimerStore.loadAll().contains(where: { $0.id == picked.id }) {
                TimerReminders.set([], for: picked.id)
            }
            return
        }
        // A removal still offering Undo is final now: its toast goes too (#5).
        finishPendingRemoval(refreshingCompose: true)
        isSending = true

        let payload: TimerPayload
        if let stored = TimerStore.loadAll().first(where: { $0.id == picked.id }) {
            // Re-sharing an existing timer: send its newest state, and leave its alerts
            // alone — re-saving the copy the picker loaded overwrote changes made since,
            // and a notification here doubled up on an AlarmKit alarm the app owns.
            payload = stored.advancedSequence()
        } else if isExisting {
            // Deleted (here or on another device) after the picker loaded it — saving the
            // picker's copy would bring it back.
            isSending = false
            return
        } else {
            payload = picked
            TimerStore.save(payload)
            CloudSyncController.postStoreChangedAcrossProcesses()
            NotificationScheduler.scheduleAlert(for: payload)
            TimerReminders.sync(payload)
            // The card used to appear only after reopening its bubble.
            LiveActivityController.start(for: payload)
        }

        promptForDisplayNameIfNeeded { [weak self] in
            // A new timer, or one this person owns: one invite for this message, with its
            // rights (ShareInvites). Someone else's timer: its share link (people ask).
            if let access {
                self?.sendInvite(payload: payload, mode: mode, access: access, conversation: conversation)
                return
            }
            // A shared timer whose link iCloud didn't give goes as a copy; say so once it's
            // sent (holes L4; owner, 2026-12-17). A timer never shared is a copy anyway.
            let wasShared = CloudLinkStore.get(timerID: payload.id)?.isShared == true
            CloudSyncController.createShare(for: payload) { [weak self] shareURL in
                DispatchQueue.main.async {
                    // `isSending` stays set until the staging finishes (`deliver`): a tap
                    // while the message was being inserted started a second timer.
                    self?.deliver(payload: payload, mode: mode, shareURL: shareURL, conversation: conversation,
                                  saysSentAsCopy: wasShared && shareURL == nil)
                }
            }
        }
    }

    /// Sends only once iCloud made the invite (with its rights). A copy would let the
    /// person who gets it change their own version, so it is sent only if they say so.
    /// The timer is already running here either way (no rollback, as in `deliver`).
    /// `pending`: an invite that timed out and may still land. Try Again waits for it
    /// rather than making a second one (`ShareInvites.sendInvite(retrying:…)`).
    private func sendInvite(payload: TimerPayload, mode: TimerShareMode, access: CloudSyncController.ShareAccess,
                            conversation: MSConversation, pending: ShareInvites.InviteAttempt? = nil) {
        Task { @MainActor [weak self] in
            var url: URL?
            let (outcome, stillPending) = await ShareInvites.sendInvite(
                retrying: pending, timeout: 6,
                lookup: { id in await ShareInvites.withTimeout(6) { await ShareInvites.inviteLink(for: payload, participantID: id) } ?? .unreachable },
                start: { ShareInvites.startInvite(for: payload, access: access, label: nil) })
            switch outcome {
            case .link(let made, let participantID):
                url = made
                StagedInvites.note(link: made.absoluteString, timerID: payload.id, participantID: participantID)
            case .everyoneShare:
                // Shared before invites: its own link, as before (switching removes
                // everyone on it, so that stays an explicit choice in the app). Its
                // rights are the share's, not the ones picked here: send it as is
                // only when they match, otherwise say so first.
                let share: CKShare? = await ShareInvites.withTimeout(6) {
                    await withCheckedContinuation { continuation in
                        CloudSyncController.fetchShare(for: payload) { continuation.resume(returning: $0?.0) }
                    }
                } ?? nil
                let shareAccess = share.flatMap { CloudSyncController.ShareAccess($0.publicPermission) }
                guard let self else { return }
                if shareAccess == access { return self.sendEveryoneLink(payload: payload, mode: mode, conversation: conversation) }
                guard self.presentedViewController == nil, self.view.window != nil else { return self.endSendWithoutSending() }
                let alert = UIAlertController(
                    title: String(localized: "Shared the older way"),
                    message: String(localized: "Everyone with this timer's link has the same rights, set when it was first shared. To choose what each person can do, open it in Timer and tap People."),
                    preferredStyle: .alert
                )
                alert.addAction(UIAlertAction(title: String(localized: "Send Its Link"), style: .default) { [weak self] _ in
                    self?.sendEveryoneLink(payload: payload, mode: mode, conversation: conversation)
                })
                alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel) { [weak self] _ in
                    self?.endSendWithoutSending()
                })
                self.present(alert, animated: true)
                return
            case .notOwner:
                // Someone else's timer (it changed hands meanwhile): its own link, as for
                // any timer this person doesn't own; never a copy offered as a fix (L2).
                guard let self else { return }
                guard self.presentedViewController == nil, self.view.window != nil else { return self.endSendWithoutSending() }
                let alert = UIAlertController(
                    title: String(localized: "Couldn't make the invite"),
                    message: String(localized: "Only the timer's owner can invite people. People who get its link ask the owner to join."),
                    preferredStyle: .alert
                )
                alert.addAction(UIAlertAction(title: String(localized: "Send Its Link"), style: .default) { [weak self] _ in
                    guard let newest = self?.newestForRetry(payload) else { return }
                    CloudSyncController.createShare(for: newest) { [weak self] shareURL in
                        DispatchQueue.main.async {
                            self?.deliver(payload: newest, mode: mode, shareURL: shareURL, conversation: conversation,
                                          saysSentAsCopy: shareURL == nil)
                        }
                    }
                })
                alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel) { [weak self] _ in
                    self?.endSendWithoutSending()
                })
                self.present(alert, animated: true)
                return
            case .timerUnavailable:
                // Deleted, or being deleted or accepted elsewhere: nothing to send. Still
                // stored (an accept or a delete in flight): end the send and say so, or
                // Share stayed dead until the extension restarted (cross-check N3).
                guard let self else { return }
                guard self.newestForRetry(payload) != nil else { return }
                self.endSendWithoutSending()
                guard self.presentedViewController == nil, self.view.window != nil else { return }
                let alert = UIAlertController(title: String(localized: "Not sent"),
                                              message: String(localized: "This timer is being changed elsewhere. Try again in a moment."),
                                              preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .cancel))
                self.present(alert, animated: true)
                return
            default: break
            }
            guard let self else { return }
            if let url {
                self.deliver(payload: payload, mode: mode, shareURL: url, conversation: conversation)
                return
            }
            guard self.presentedViewController == nil, self.view.window != nil else {
                ShareInvites.abandon(stillPending, of: payload)
                return self.endSendWithoutSending()
            }
            // A timeout is not a failure: the invite may still land (audit M3). A failure
            // says what to do (sign in, connection), not only "iCloud didn't answer".
            let timedOut: Bool = { if case .timedOut = outcome { true } else { false } }()
            let reason = timedOut ? String(localized: "iCloud is slow. The invite may still be on its way: Try Again sends it once it arrives.")
                : ShareInvites.failureText(for: await ShareInvites.iCloudProblem())
            let alert = UIAlertController(
                title: String(localized: "Couldn't make the invite"),
                message: reason + "\n\n" + String(localized: "Without iCloud, Timer can only send a copy, and whoever gets a copy can change their own version."),
                preferredStyle: .alert
            )
            // Both send the timer as it is now, not as it was at Send (owner's call, #7).
            alert.addAction(UIAlertAction(title: String(localized: "Try Again"), style: .default) { [weak self] _ in
                guard let newest = self?.newestForRetry(payload) else { return }
                self?.sendInvite(payload: newest, mode: mode, access: access, conversation: conversation, pending: stillPending)
            })
            alert.addAction(UIAlertAction(title: String(localized: "Send a Copy Anyway"), style: .default) { [weak self] _ in
                // An invite still on its way, or one whose save landed though it reported
                // a failure, would sit with a link nobody has: cancel it (sharing #7).
                ShareInvites.abandon(stillPending, of: payload)
                guard let newest = self?.newestForRetry(payload) else { return }
                self?.deliver(payload: newest, mode: mode, shareURL: nil, conversation: conversation)
            })
            alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel) { [weak self] _ in
                ShareInvites.abandon(stillPending, of: payload)
                self?.endSendWithoutSending()
            })
            self.present(alert, animated: true)
        }
    }

    /// The stored timer as it is now, for a retry after a failed invite: paused, edited
    /// or extended meanwhile, that's what goes. Deleted meanwhile: nothing is sent, and
    /// the person is told why.
    private func newestForRetry(_ payload: TimerPayload) -> TimerPayload? {
        if let stored = TimerStore.loadAll().first(where: { $0.id == payload.id }) {
            return stored.advancedSequence()
        }
        endSendWithoutSending()
        if presentedViewController == nil, view.window != nil {
            let alert = UIAlertController(title: String(localized: "Not sent"),
                                          message: String(localized: "This timer was deleted while it was being shared."),
                                          preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .cancel))
            present(alert, animated: true)
        }
        return nil
    }

    /// A share from before invites: its own link, with the share's own rights.
    private func sendEveryoneLink(payload: TimerPayload, mode: TimerShareMode, conversation: MSConversation) {
        CloudSyncController.createShare(for: payload) { [weak self] shareURL in
            DispatchQueue.main.async { self?.deliver(payload: payload, mode: mode, shareURL: shareURL, conversation: conversation) }
        }
    }

    /// Nothing was sent, but the timer is running and listed under "Share a running
    /// timer": reset the form as `deliver` does, or a second Start & Share would compose a
    /// second timer.
    private func endSendWithoutSending() {
        isSending = false
        composeGeneration = UUID()
        if showingCompose { presentComposeView() }
    }

    /// A per-person share this person isn't on (a used invite, or a forwarded link): the
    /// copy this bubble just saved would never follow the owner's timer, so it goes, and
    /// they can ask the owner to let them in (the app adds the timer once they do).
    private func offerAccessRequest(_ request: CloudSyncController.AccessRequestNeeded, timerID: String, removeCopy: Bool) {
        // CloudKit can answer seconds later: only take over the screen while this
        // timer's bubble is still the one open, nothing is presented, no send runs and the
        // person hasn't gone on to the compose form (it may be half filled). Read before
        // removing the copy below, which shows compose itself.
        let stillOpen = TimerPayload.from(url: activeConversation?.selectedMessage?.url)?.id == timerID
        let wasComposing = showingCompose
        if removeCopy, CloudLinkStore.get(timerID: timerID) == nil {
            TimerStore.delete(id: timerID)
            NotificationScheduler.cancel(id: timerID)
            TimerReminders.cancel(id: timerID)
            LiveActivityController.end(id: timerID)
            CloudSyncController.postStoreChangedAcrossProcesses()
            NotificationCenter.default.post(name: TimerRunningView.storeChange, object: nil)
            if stillOpen, !showingCompose { presentComposeView() }
        }
        guard stillOpen, !wasComposing, presentedViewController == nil, view.window != nil, !isSending else { return }
        // Full-height screen in place of the compose view (owner's pick, 2026-12-09).
        // Reopened after asking: it says so rather than offering to ask again.
        let asked = ShareInvites.PendingRequests.all()[timerID] != nil
        showingCompose = false
        presentRoot(AnyView(AskToJoinView(label: request.label, ownerName: request.ownerName, step: asked ? .waiting : .ask, onAsk: {
            let sent = await ShareInvites.withTimeout(10) { await ShareInvites.requestAccess(request.shareURL) } ?? false
            if sent {
                ShareInvites.PendingRequests.set(.init(shareURL: request.shareURL, label: request.label, ownerName: request.ownerName, askedAt: Date()),
                                                 timerID: timerID)
            }
            return sent
        }, onClose: { [weak self] in
            // A copy that stayed (it was already here) goes back to its running view.
            if let kept = TimerStore.loadAll().first(where: { $0.id == timerID }) {
                self?.presentRunningView(payload: kept.advancedSequence())
            } else {
                self?.presentComposeView()
            }
        }, onStopWaiting: { [weak self] in
            ShareInvites.PendingRequests.stopWaiting(timerID: timerID)
            self?.presentComposeView()
        }).id(timerID)))
        if presentationStyle == .compact { requestPresentationStyle(.expanded) }
    }

    private var isSending = false
    /// Which send `isSending` belongs to, for the safety reset in `deliver`.
    private var sendGeneration = 0

    /// One-time prompt for DisplayNameStore.name — see DisplayNameStore.swift. Skipping
    /// (Skip, or dismissing) just falls back to "Someone" in attribution; nothing here
    /// blocks on it, including this call site itself, which proceeds either way.
    private func promptForDisplayNameIfNeeded(then completion: @escaping () -> Void) {
        // Only when the alert can really show: a failed `present` never ran `completion`,
        // leaving `isSending` set (Share dead) after the timer was already started.
        guard DisplayNameStore.shouldPrompt, presentedViewController == nil, view.window != nil else {
            completion()
            return
        }
        let alert = UIAlertController(
            title: String(localized: "What should we call you?"),
            message: String(localized: "Shown to people you share timers with, like \"Sam paused Pasta.\" You can change it any time in Timer's Settings."),
            preferredStyle: .alert
        )
        alert.addTextField { $0.placeholder = String(localized: "Your name") }
        alert.addAction(UIAlertAction(title: String(localized: "Skip"), style: .cancel) { _ in
            DisplayNameStore.declined = true
            completion()
        })
        alert.addAction(UIAlertAction(title: String(localized: "Continue"), style: .default) { [weak alert] _ in
            let trimmed = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !trimmed.isEmpty { DisplayNameStore.name = trimmed }
            completion()
        })
        present(alert, animated: true)
    }

    private func deliver(payload: TimerPayload, mode: TimerShareMode, shareURL: URL?, conversation: MSConversation,
                         saysSentAsCopy: Bool = false) {
        let link = payload.url(liveShare: shareURL)
        // A share sent: the person is done with the compose form, so a later tap on the
        // bubble they left shows its timer again.
        leftMessageURL = nil
        // On main (Messages calls back on its own queue): ends the send and resets the
        // form — even when staging failed, since the timer is already running and now
        // shows under "Share a running timer"; a still-filled form made the retry a
        // second timer. A timer started here is never removed without the person's
        // Delete (decided 2026-12-09: no rollback for an unsent message — a link
        // reports nothing either way, and a timer someone relies on must not vanish).
        sendGeneration += 1
        let generation = sendGeneration
        // Messages normally always calls the insert back; if it never does, Share would
        // stay dead until the extension restarts. Release it after a while regardless.
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
            guard let self, self.sendGeneration == generation, self.isSending else { return }
            self.isSending = false
        }
        let finish: () -> Void = { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.sendGeneration == generation else { return }
                self.isSending = false
                self.composeGeneration = UUID()
                if self.showingCompose { self.presentComposeView() }
                if saysSentAsCopy, self.presentedViewController == nil, self.view.window != nil {
                    Task { @MainActor [weak self] in
                        // Signed out says so, not "iCloud didn't answer" (cross-check M2).
                        let account = await ShareInvites.iCloudProblem()
                        guard let self else { return }
                        guard self.presentedViewController == nil, self.view.window != nil else { return self.dismiss() }
                        let alert = UIAlertController(title: account == nil ? String(localized: "Sent as a copy (iCloud didn't answer).") : String(localized: "Sent as a copy."),
                                                      message: account.map { ShareInvites.failureText(for: $0) }, preferredStyle: .alert)
                        alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .cancel) { [weak self] _ in self?.dismiss() })
                        self.present(alert, animated: true)
                    }
                    return
                }
                self.dismiss()
            }
        }

        switch mode {
        case .link:
            let text = "\(payload.shareMessage)\n\(link.absoluteString)"
            conversation.insertText(text) { error in
                if let error {
                    print("SharedTimer insertText error: \(error)")
                }
                finish()
            }

        case .appCard:
            // Re-sharing while this timer's own card is the selected message continues its
            // session, and Messages collapses the older card to its summary (seen in the
            // simulator, iOS 27.2, 2026-11-27). Only then: reusing the same session (even
            // the same session id, archived) without the card selected leaves both cards
            // full — checked both ways (M11). A new card starts its own session.
            let selected = conversation.selectedMessage
            let selectedSession = selected.flatMap { TimerPayload.from(url: $0.url)?.id } == payload.id ? selected?.session : nil
            let session = selectedSession ?? MSSession()
            let message = MSMessage(session: session)
            #if DEBUG
            Self.debugLog("deliver selected=\(selected != nil) selectedSession=\(selectedSession.map { "\($0)" } ?? "nil") using=\(session) payload=\(payload.id.prefix(8))")
            #endif
            let layout = MSMessageTemplateLayout()
            layout.caption = payload.label
            layout.subcaption = payload.isExpired ? "Timer done" : subcaption(for: payload)
            message.layout = layout
            message.url = link
            message.summaryText = "Shared \(payload.kind == .countdown ? "countdown" : "timer"): \(payload.label)"

            conversation.insert(message) { error in
                if let error {
                    print("SharedTimer insert error: \(error)")
                }
                finish()
            }
        }
    }

    /// The card's second line (English, like the rest of the card — see CLAUDE.md). A
    /// clock time was formatted in the sender's zone and stale for a paused timer; the
    /// timer's own length reads right anywhere.
    private func subcaption(for payload: TimerPayload) -> String {
        if payload.isPending(), let start = payload.scheduledStartDate { return "Starts \(TimeFormat.targetDate(start))" }
        if payload.isPaused { return "Paused · \(TimeFormat.display(payload.remaining)) left" }
        if payload.sequence != nil || payload.kind == .timer { return payload.shareSummary }
        return "→ \(TimeFormat.targetDate(payload.endDate))"
    }
}

/// What a removal took away, for Undo.
private struct RemovalSnapshot {
    let payload: TimerPayload
    let readOnly: Bool
    let alarmKitArmed: Bool
    let reminders: Set<TimerReminder>
    let finishAcknowledged: Bool
    /// The celebration moment already seen: `TimerStore.delete` forgets it, and Undo
    /// showed the moment again (deeper audit R4; the app keeps it the same way).
    var seenEnd: Date? = nil
    /// A timer shared with this person: the removal leaves the share once Undo is over.
    var leavesShare = false
    /// In iCloud when removed: gone from there by Undo means deleted elsewhere (as in
    /// the app; Messages restored it as a plain copy).
    var hadLink = false
}

